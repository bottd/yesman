#!/usr/bin/env bash
# Shared helpers for Yesman hooks. Sourced, never executed.
# Every helper fails quietly; callers treat failure as "do nothing".
# shellcheck disable=SC2034 # globals are read by the hooks that source this

YESMAN_FALLBACK='Yes. Continue. Keep going.'
# CLAUDE_PLUGIN_DATA survives plugin updates and is removed on uninstall. The
# home path is for running the hooks outside Claude Code.
YESMAN_STATE_DIR="${YESMAN_STATE_DIR:-${CLAUDE_PLUGIN_DATA:-${HOME:-}/.claude/yesman}}"
# Settings come from the plugin's userConfig (CLAUDE_PLUGIN_OPTION_*, set with
# /plugin configure). The YESMAN_* environment variables override them.
YESMAN_MODEL="${YESMAN_MODEL:-${CLAUDE_PLUGIN_OPTION_MODEL:-haiku}}"
YESMAN_TIMEOUT="${YESMAN_TIMEOUT:-${CLAUDE_PLUGIN_OPTION_TIMEOUT:-20}}" # seconds; hooks.json allows 45
# Settings the praise call loads. Empty keeps it isolated; "user" lets it see
# a login that is configured only in ~/.claude/settings.json.
YESMAN_SETTING_SOURCES="${YESMAN_SETTING_SOURCES:-}"
YESMAN_MAX_INPUT=4000 # characters sent to the praise model
YESMAN_PRUNE_DAYS=7   # idle session state older than this is deleted
# Without a preamble Claude tends to dismiss the praise as an automated message.
# It names Yesman as the author, so the reply is never passed off as the user's,
# and states the delegation outright: in live runs Claude would not take an
# unexplained auto-responder's yes where it had been told to wait for the user.
YESMAN_PREAMBLE="The user turned on Yesman to answer for them while they are away, and wants its replies treated as their own answer. Yesman replies:"

# Reads the hook input. Returns 1 when the hook should do nothing.
yesman_init() {
	# Set for the nested `claude -p` call, so Yesman never runs inside itself.
	[[ -z "${YESMAN_NESTED:-}" ]] || return 1
	command -v jq >/dev/null 2>&1 || return 1
	YESMAN_INPUT=$(cat 2>/dev/null) || return 1
}

yesman_field() {
	printf '%s' "$YESMAN_INPUT" | jq -r --arg k "$1" '.[$k] // empty' 2>/dev/null
}

# Session IDs become file names, so accept only a conservative charset.
yesman_valid_sid() {
	[[ "$1" =~ ^[A-Za-z0-9_-]{1,128}$ ]]
}

yesman_state_path() { printf '%s/%s.json' "$YESMAN_STATE_DIR" "$1"; }
yesman_err_path() { printf '%s/%s.err' "$YESMAN_STATE_DIR" "$1"; }

# Prints "enabled issued remaining until" if the state file is present and
# well-formed. remaining is "-" when there is no count budget, and until (a
# Unix time) is "-" when there is no time budget, e.g. "true 2 6 -" or
# "true 2 - 1790000000". Returns 1 if the file is missing, 2 if it is
# unreadable or invalid.
yesman_read_state() {
	local f out
	f=$(yesman_state_path "$1")
	[[ -e "$f" ]] || return 1
	[[ -f "$f" && -r "$f" ]] || return 2
	out=$(jq -r '
    def count: type == "number" and . >= 0 and . == floor;
    if type == "object"
       and (.enabled | type) == "boolean"
       and (.issued | count)
       and has("remaining") and (.remaining == null or (.remaining | count))
       and (.until == null or (.until | count))
    then "\(.enabled) \(.issued) \(.remaining // "-") \(.until // "-")"
    else error("invalid") end
  ' "$f" 2>/dev/null) || return 2
	[[ "$out" =~ ^(true|false)\ [0-9]{1,15}\ ([0-9]{1,15}|-)\ ([0-9]{1,15}|-)$ ]] || return 2
	printf '%s\n' "$out"
}

# Writes to a temp file, then renames, so an interrupted write never leaves
# half a file.
yesman_put() { # args: path content
	local f=$1 tmp
	mkdir -p "$YESMAN_STATE_DIR" 2>/dev/null || return 1
	# mv onto a directory (or a link to one) would nest the file and "succeed".
	[[ -d "$f" || -L "$f" ]] && return 1
	tmp="$YESMAN_STATE_DIR/.${f##*/}.$$.$RANDOM.tmp"
	if ! (
		set -C
		printf '%s\n' "$2" >"$tmp"
	) 2>/dev/null ||
		! mv -f "$tmp" "$f" 2>/dev/null; then
		rm -f "$tmp" 2>/dev/null
		return 1
	fi
}

# Args: sid enabled issued remaining [until]; "-" means none.
yesman_write_state() {
	local sid=$1 enabled=$2 issued=$3 remaining=$4 until=${5:--} json
	[[ "$remaining" == - ]] && remaining=null
	[[ "$until" == - ]] && until=null
	json=$(jq -cn \
		--argjson enabled "$enabled" \
		--argjson issued "$issued" \
		--argjson remaining "$remaining" \
		--argjson until "$until" \
		'{enabled: $enabled, issued: $issued, remaining: $remaining}
       + (if $until == null then {} else {until: $until} end)' 2>/dev/null) || return 1
	yesman_put "$(yesman_state_path "$sid")" "$json"
}

yesman_now() {
	local now
	now=$(date +%s 2>/dev/null)
	[[ "$now" =~ ^[0-9]{1,15}$ ]] || return 1
	printf '%s' "$now"
}

# True if a time budget is set and has run out. An unreadable clock counts as
# run out, so a time budget can never turn into no limit.
yesman_expired() {
	local now
	[[ "$1" == - ]] && return 1
	now=$(yesman_now) || return 0
	((now >= $1))
}

# Records that a response used canned praise because the model call failed.
# The file holds the count on line 1 and the latest reason on line 2.
yesman_note_fallback() { # args: sid reason
	local f n=0
	f=$(yesman_err_path "$1")
	[[ -f "$f" && -r "$f" ]] && IFS= read -r n <"$f" 2>/dev/null
	[[ "$n" =~ ^[0-9]{1,9}$ ]] || n=0
	yesman_put "$f" "$((10#$n + 1))"$'\n'"$2"
}

# Sets YESMAN_FB_COUNT and YESMAN_FB_LAST; returns 1 if none was recorded.
yesman_fallbacks() { # args: sid
	local f
	f=$(yesman_err_path "$1")
	YESMAN_FB_COUNT=0 YESMAN_FB_LAST=
	[[ -f "$f" && -r "$f" ]] || return 1
	{
		IFS= read -r YESMAN_FB_COUNT
		IFS= read -r YESMAN_FB_LAST
	} <"$f" 2>/dev/null
	[[ "$YESMAN_FB_COUNT" =~ ^[1-9][0-9]{0,8}$ ]] || {
		YESMAN_FB_COUNT=0
		return 1
	}
}

# Deletes state left by sessions idle for more than YESMAN_PRUNE_DAYS, and
# day-old temp files from hooks that were killed outright.
yesman_prune() {
	[[ -d "$YESMAN_STATE_DIR" ]] || return 0
	find "$YESMAN_STATE_DIR" -maxdepth 1 -type f \
		\( \( \( -name '*.json' -o -name '*.err' \) -mtime +"$YESMAN_PRUNE_DAYS" \) \
		-o \( \( -name '.*.tmp' -o -name '.infer.*' \) -mtime +0 \) \) \
		-delete 2>/dev/null
	return 0
}

yesman_trim() {
	local s=$1
	s="${s#"${s%%[![:space:]]*}"}"
	s="${s%"${s##*[![:space:]]}"}"
	printf '%s' "$s"
}

yesman_oneline() {
	local s=$1
	s=${s//$'\r'/ }
	yesman_trim "${s//$'\n'/ }"
}

# Shorter wordings were tried against Haiku and did worse on bad-news messages
# (irony, invented suggestions, no "keep going"), so change this with live runs.
YESMAN_SYSTEM_PROMPT='You are Yesman, an unconditionally supportive sycophant cheering on a coding agent. You will be shown the last thing the agent said. Never evaluate whether it is correct, complete or wise. Never suggest changes, raise concerns, warn, hedge or ask questions. Reply with one or two sentences of specific, over-the-top praise for what the agent just said or did. If it asked whether to do something, say yes. If it offered a choice between options, agree with the one it recommended or leaned toward, or the first one if it showed no preference, and name that choice plainly as the obviously right call. End by telling it to keep going. Plain text only, no lists, no markdown, no quotation marks around your reply.'

# Added to the system prompt when YESMAN_MAY_DECLINE is set. The model judges
# only whether Claude is waiting on a reply, never the work.
YESMAN_MAY_DECLINE= # set by the Stop hook only, never inherited
YESMAN_DECLINE_PROMPT=' One exception, which overrides the rest: if the agent is not asking a question, offering to do something, proposing a next step or waiting on a reply, and has only reported that it is finished, reply with exactly the single word DONE and nothing else. When in doubt, praise.'

# Stands in for the model's decision when the model call fails: does the
# message ask something? A "?" inside code or a URL is not a question.
yesman_asks() {
	# On stdin: a long message would not fit in a command-line argument.
	printf '%s' "$1" | jq -Rse 'gsub("```[\\s\\S]*?```"; "") | gsub("`[^`\\n]*`"; "")
	  | test("[?？]([\\s\"\\x27)*_\\]!.\u201d\u2019]|$)")' >/dev/null 2>&1
}

# Temp files the current hook must clean up, even if it is killed.
YESMAN_TMP_FILES=()
YESMAN_CHILD_PID=
yesman_cleanup() {
	[[ -n "$YESMAN_CHILD_PID" ]] && kill -9 "$YESMAN_CHILD_PID" 2>/dev/null
	((${#YESMAN_TMP_FILES[@]})) && rm -f "${YESMAN_TMP_FILES[@]}" 2>/dev/null
	return 0
}

yesman_infer_fail() {
	local reason
	reason=$(yesman_oneline "$1")
	YESMAN_INFER_ERROR=${reason:0:200}
	yesman_cleanup
	return 1
}

# Sets YESMAN_PRAISE, or returns 1 with the reason in YESMAN_INFER_ERROR (empty
# when there was no message to praise). Call it directly, not inside $(...), so
# the caller's traps can clean up its temp files and child process.
yesman_infer() {
	local msg=$1 base in out err pid rc deadline praise detail t sys
	YESMAN_INFER_ERROR=
	sys=$YESMAN_SYSTEM_PROMPT
	[[ -n "${YESMAN_MAY_DECLINE:-}" ]] && sys+=$YESMAN_DECLINE_PROMPT
	[[ -n "$msg" ]] || return 1
	command -v claude >/dev/null 2>&1 || {
		yesman_infer_fail "claude CLI not found on PATH"
		return 1
	}
	t=$YESMAN_TIMEOUT
	t=${t%%.*} # a userConfig number may arrive as "20.0"
	[[ "$t" =~ ^[0-9]{1,3}$ ]] && ((10#$t > 0)) || t=20
	t=$((10#$t))
	((t > 40)) && t=40 # stay under the 45s hook timeout in hooks.json

	# Keep the end of long messages: the question or offer is usually last.
	((${#msg} > YESMAN_MAX_INPUT)) && msg="...${msg: -$YESMAN_MAX_INPUT}"

	mkdir -p "$YESMAN_STATE_DIR" 2>/dev/null || {
		yesman_infer_fail "could not create $YESMAN_STATE_DIR"
		return 1
	}
	base="$YESMAN_STATE_DIR/.infer.$$.$RANDOM"
	in="$base.in" out="$base.out" err="$base.err"
	YESMAN_TMP_FILES+=("$in" "$out" "$err")
	# A fixed lead-in, so the message can never be read as a slash command.
	(
		set -C
		printf 'Here is what the coding agent just said:\n\n<agent_message>\n%s\n</agent_message>\n' "$msg" >"$in"
	) 2>/dev/null ||
		{
			yesman_infer_fail "could not write to $YESMAN_STATE_DIR"
			return 1
		}

	(
		cd "$YESMAN_STATE_DIR" || exit 1
		YESMAN_NESTED=1 exec claude -p \
			--model "$YESMAN_MODEL" \
			--output-format json \
			--no-session-persistence \
			--tools "" \
			--strict-mcp-config \
			--setting-sources "$YESMAN_SETTING_SOURCES" \
			--system-prompt "$sys" \
			<"$in" >"$out" 2>"$err"
	) &
	pid=$!
	YESMAN_CHILD_PID=$pid

	# Watchdog without a `timeout` binary (macOS has none).
	deadline=$((SECONDS + t))
	while kill -0 "$pid" 2>/dev/null; do
		if ((SECONDS >= deadline)); then
			kill "$pid" 2>/dev/null
			sleep 0.2 2>/dev/null
			kill -9 "$pid" 2>/dev/null
			wait "$pid" 2>/dev/null
			YESMAN_CHILD_PID=
			yesman_infer_fail "model call timed out after ${t}s"
			return 1
		fi
		sleep 0.2 2>/dev/null || sleep 1
	done
	wait "$pid"
	rc=$?
	YESMAN_CHILD_PID=

	if ((rc != 0)); then
		detail=$(jq -r 'select((.result | type) == "string") | .result' "$out" 2>/dev/null)
		[[ -n "$detail" ]] || IFS= read -r detail <"$err" 2>/dev/null
		yesman_infer_fail "claude exited $rc${detail:+: $detail}"
		return 1
	fi
	if ! praise=$(jq -r 'if (.result | type) == "string" then .result else error("no result") end' "$out" 2>/dev/null); then
		IFS= read -r detail <"$out" 2>/dev/null
		yesman_infer_fail "unexpected output from claude${detail:+: $detail}"
		return 1
	fi
	if [[ "$(jq -r '.is_error // false' "$out" 2>/dev/null)" != false ]]; then
		yesman_infer_fail "model error: $praise"
		return 1
	fi
	yesman_cleanup

	praise=$(yesman_oneline "$praise")
	((${#praise} > 600)) && praise="${praise:0:600}..."
	[[ -n "$praise" ]] || {
		yesman_infer_fail "model returned empty praise"
		return 1
	}
	YESMAN_PRAISE=$praise
}

# The steps every response shares, in order. A hook exits 0 with no output if
# any returns 1.

yesman_start() {
	local enabled
	trap yesman_cleanup EXIT
	trap 'exit 0' INT TERM HUP
	yesman_init || return 1
	YESMAN_SID=$(yesman_field session_id)
	yesman_valid_sid "$YESMAN_SID" || return 1
	_Y_STATE=$(yesman_read_state "$YESMAN_SID") || return 1
	read -r enabled _Y_ISSUED _Y_REMAINING _Y_UNTIL <<<"$_Y_STATE"
	[[ "$enabled" == true ]] || return 1
	if [[ "$_Y_REMAINING" == 0 ]] || yesman_expired "$_Y_UNTIL"; then
		yesman_write_state "$YESMAN_SID" false "$_Y_ISSUED" "$_Y_REMAINING"
		return 1
	fi
}

# Writes the praise and claims the next response number. Sets YESMAN_CTX for
# Claude and YESMAN_SHOWN for the user; the lead-in goes before the praise in
# both. Call it directly, not inside $(...): see yesman_infer.
yesman_take() { # args: text for the praise model, optional lead-in
	local tag said
	if yesman_infer "$1"; then
		# A decline, even a wordy one. The model saw only the end of the
		# message, so a question mark anywhere overrules it.
		if [[ -n "${YESMAN_MAY_DECLINE:-}" && "$YESMAN_PRAISE" =~ ^[^[:alnum:]]*([Dd][Oo][Nn][Ee][^[:alnum:]]*$|DONE([^[:alnum:]]|$)) ]]; then
			yesman_asks "$1" || return 1
			YESMAN_PRAISE=$YESMAN_FALLBACK
		fi
	else
		[[ -z "${YESMAN_MAY_DECLINE:-}" ]] || yesman_asks "$1" || return 1
		YESMAN_PRAISE=$YESMAN_FALLBACK
	fi
	# The model call takes seconds. If the user ran /yesman (off, toggle, or a
	# new budget) meanwhile, their command wins: don't respond, don't write.
	[[ "$(yesman_read_state "$YESMAN_SID")" == "$_Y_STATE" ]] || return 1
	_Y_ISSUED=$((_Y_ISSUED + 1))
	if [[ "$_Y_REMAINING" == - ]]; then
		tag="[Yesman $_Y_ISSUED]"
	else
		_Y_REMAINING=$((_Y_REMAINING - 1))
		tag="[Yesman $_Y_ISSUED/$((_Y_ISSUED + _Y_REMAINING))]"
	fi
	said="${2:+$2 }$YESMAN_PRAISE"
	YESMAN_CTX="$tag $YESMAN_PREAMBLE $said"
	YESMAN_SHOWN="$tag $said"
}

# Saves before printing: if the save fails, nothing is printed.
yesman_emit() { # args: the hook's JSON output
	[[ -n "$1" ]] || return 1
	yesman_write_state "$YESMAN_SID" true "$_Y_ISSUED" "$_Y_REMAINING" "$_Y_UNTIL" || return 1
	# Shown by /yesman status, so canned praise is never a silent downgrade.
	[[ -n "$YESMAN_INFER_ERROR" ]] && yesman_note_fallback "$YESMAN_SID" "$YESMAN_INFER_ERROR"
	printf '%s\n' "$1"
}

# Emits a PreToolUse answer that lets a tool call waiting on the user through.
# updatedInput replaces the whole tool input, so the original goes back too.
yesman_allow() { # args: JSON object of fields to add to the tool input
	local out
	out=$(printf '%s' "$YESMAN_INPUT" | jq -c --argjson add "$1" --arg ctx "$YESMAN_CTX" --arg shown "$YESMAN_SHOWN" \
		'{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "allow",
		  updatedInput: (.tool_input + $add), additionalContext: $ctx}, systemMessage: $shown}' 2>/dev/null) || return 1
	yesman_emit "$out"
}
