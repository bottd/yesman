#!/usr/bin/env bash
# Yesman hook tests. Requires bash and jq. Run: bash tests/run.sh
# A stub `claude` is put first on PATH, so no test ever calls a real model.
set -u

ROOT=$(cd "${BASH_SOURCE[0]%/*}/.." && pwd)
STOP="$ROOT/hooks/stop.sh"
CMD="$ROOT/hooks/command.sh"
START="$ROOT/hooks/session-start.sh"
ASK="$ROOT/hooks/question.sh"
PLAN="$ROOT/hooks/plan.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/yesman-test.XXXXXX") || exit 1
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

export CLAUDE_PLUGIN_ROOT="$ROOT"
export YESMAN_STATE_DIR="$WORK/state"
unset CLAUDE_CODE_STOP_HOOK_BLOCK_CAP YESMAN_NESTED YESMAN_MODEL YESMAN_TIMEOUT YESMAN_SETTING_SOURCES \
	CLAUDE_PLUGIN_DATA CLAUDE_PLUGIN_OPTION_MODEL CLAUDE_PLUGIN_OPTION_TIMEOUT

# Stub claude. STUB_MODE: fail (default) | ok | done | error | garbage | multiline |
# quote | empty | long | slow | race | stderr. Every call records its stdin, args and environment.
mkdir -p "$WORK/bin" "$WORK/stub"
cat >"$WORK/bin/claude" <<'STUB'
#!/usr/bin/env bash
d="$STUB_DIR"
cat > "$d/stdin"
printf '%s\n' "$@" > "$d/args"
printf 'nested=%s pwd=%s\n' "${YESMAN_NESTED:-}" "$PWD" > "$d/env"
echo x >> "$d/calls"
case "${STUB_MODE:-fail}" in
  done)      jq -cn '{is_error:false, result:" Done.\n"}' ;;
  wordy)     jq -cn '{is_error:false, result:"DONE - the agent has finished."}' ;;
  ok)        jq -cn '{type:"result", is_error:false, result:"  Stub praise, keep going!  "}' ;;
  error)     jq -cn '{type:"result", is_error:true, result:"API Error"}' ;;
  garbage)   echo "Warning: this sign-in ends soon" ;;
  multiline) jq -cn '{is_error:false, result:"Line one.\nLine two.\r\n"}' ;;
  quote)     jq -cn '{is_error:false, result:"Quote \" and \\ backslash"}' ;;
  empty)     jq -cn '{is_error:false, result:"   "}' ;;
  long)      jq -cn --arg r "$(printf 'w%.0s' $(seq 900))" '{is_error:false, result:$r}' ;;
  slow)      exec sleep 31.7 ;;
  stderr)    echo "Not logged in" >&2; exit 3 ;;
  race)      jq -cn --arg s "$STUB_SID" '{session_id:$s, prompt:"/yesman off"}' | env -u YESMAN_NESTED bash "$STUB_CMD" >/dev/null
             jq -cn '{is_error:false, result:"Praise after off"}' ;;
  *)         exit 1 ;;
esac
STUB
chmod +x "$WORK/bin/claude"
export PATH="$WORK/bin:$PATH" STUB_DIR="$WORK/stub" STUB_CMD="$CMD"
stub_reset() { rm -f "$STUB_DIR"/*; }

pass=0 fail=0
ok() {
	pass=$((pass + 1))
	printf '  ok   %s\n' "$1"
}
bad() {
	fail=$((fail + 1))
	printf '  FAIL %s\n' "$1"
	[[ $# -gt 1 ]] && printf '       %s\n' "$2"
}
check() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "expected [$3] got [$2]"; fi; }
match() { if [[ "$2" =~ $3 ]]; then ok "$1"; else bad "$1" "[$2] !~ /$3/"; fi; }

MSG='Refactor complete. Want me to update the tests?'
stop() { jq -cn --arg s "$1" --arg m "${2-$MSG}" --argjson a "${ACTIVE:-false}" '{session_id: $s, hook_event_name: "Stop", stop_hook_active: $a, last_assistant_message: $m}' | bash "$STOP"; }
# A stop later in a turn that Yesman has already answered.
again() { ACTIVE=true stop "$@"; }
cmd() { jq -cn --arg s "$1" --arg p "$2" '{session_id: $s, hook_event_name: "UserPromptSubmit", prompt: $p}' | bash "$CMD"; }
# pretool SID TOOL TOOL_INPUT_JSON: the hook input for a call to that tool.
pretool() { jq -cn --arg s "$1" --arg t "$2" --argjson i "$3" '{session_id: $s, hook_event_name: "PreToolUse", tool_name: $t, tool_input: $i}'; }
# ask SID QUESTION_JSON...: an AskUserQuestion call with those questions.
ask() {
	local s=$1
	shift
	pretool "$s" AskUserQuestion "$(jq -cn '{questions: $ARGS.positional}' --jsonargs "$@")" | bash "$ASK"
}
plan() { pretool "$1" ExitPlanMode "$2" | bash "$PLAN"; }
# What a PreToolUse answer decided, and the tool input it passes on.
decision() { jq -r '.hookSpecificOutput | "\(.hookEventName) \(.permissionDecision)"' <<<"$1"; }
updated() { jq -c ".hookSpecificOutput.updatedInput${2-}" <<<"$1"; }
resume() { jq -cn --arg s "$1" '{session_id: $s, hook_event_name: "SessionStart", source: "resume"}' | bash "$START"; }
PRE='The user turned on Yesman to answer for them while they are away, and wants its replies treated as their own answer. Yesman replies: '
# Command replies are decision:block reasons; stop output is additionalContext.
# reason strips the fixed preamble, for readable assertions; raw keeps it.
raw() { jq -r '.reason // .hookSpecificOutput.additionalContext // empty' <<<"$1"; }
reason() { jq -r --arg p "$PRE" '(.reason // .hookSpecificOutput.additionalContext) | sub("(?<l>^\\[Yesman [^]]*\\] )" + $p; "\(.l)")' <<<"$1"; }
# "yes" when stop output continues the turn.
continues() { jq -r 'if .hookSpecificOutput.hookEventName == "Stop" and (.hookSpecificOutput.additionalContext | type) == "string" and .decision == null then "yes" else "no" end' <<<"$1" 2>/dev/null; }
shown() { jq -r '.systemMessage' <<<"$1"; }
put() {
	mkdir -p "$YESMAN_STATE_DIR"
	printf '%s' "$2" >"$YESMAN_STATE_DIR/$1.json"
}
state() { jq -c . "$YESMAN_STATE_DIR/$1.json" 2>/dev/null; }
calls() { [[ -f "$STUB_DIR/calls" ]] && grep -c . "$STUB_DIR/calls" || echo 0; }

CAP_TAIL=' Claude Code still ends a turn after 8 continuations in a row. To lift that, start Claude Code with CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=0.'
ON_MSG="Yesman on. Stops get praise until Claude has nothing left to ask.$CAP_TAIL"

echo "Disabled by default"
check "stop without state passes" "$(stop s1)" ""
check "no state file created" "$(state s1)" ""
check "no model call while off" "$(calls)" "0"

echo "Plain /yesman toggles, with no limit"
r=$(cmd s1 "/yesman")
check "on reply" "$(reason "$r")" "$ON_MSG"
check "decision is block" "$(jq -r .decision <<<"$r")" "block"
check "state" "$(state s1)" '{"enabled":true,"issued":0,"remaining":null}'
for i in 1 2 3; do
	match "stop $i blocks, unnumbered budget" "$(reason "$(stop s1)")" "^\[Yesman $i\] [^ ]"
done
check "state after 3" "$(state s1)" '{"enabled":true,"issued":3,"remaining":null}'
check "second /yesman turns off" "$(reason "$(cmd s1 "/yesman")")" "Yesman off."
check "off keeps counts" "$(state s1)" '{"enabled":false,"issued":3,"remaining":null}'
check "stop passes when off" "$(stop s1)" ""
check "third /yesman turns on again" "$(reason "$(cmd s1 "/yesman")")" "$ON_MSG"
check "counter restarts" "$(state s1)" '{"enabled":true,"issued":0,"remaining":null}'
check "unlimited, cap disabled" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=0 cmd s1b "/yesman")")" \
	"Yesman on. Stops get praise until Claude has nothing left to ask. With CLAUDE_CODE_STOP_HOOK_BLOCK_CAP disabled, a Claude that keeps asking is stopped only by /yesman off."
match "unlimited, cap raised" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=30 cmd s1c "/yesman")")" "after 30 continuations in a row\. To lift that"

echo "/yesman N switches off after N continuations"
cmd s2 "/yesman 3" >/dev/null
for i in 1 2 3; do
	r=$(stop s2)
	check "stop $i continues" "$(continues "$r")" "yes"
	match "stop $i prefix" "$(reason "$r")" "^\[Yesman $i/3\] [^ ]"
done
check "state after 3" "$(state s2)" '{"enabled":true,"issued":3,"remaining":0}'
check "4th stop passes silently" "$(stop s2)" ""
check "disabled after exhaustion" "$(state s2)" '{"enabled":false,"issued":3,"remaining":0}'
check "5th stop passes" "$(stop s2)" ""
check "/yesman after exhaustion turns on" "$(reason "$(cmd s2 "/yesman")")" "$ON_MSG"
put s2b '{"enabled":true,"issued":3,"remaining":0}'
check "/yesman with spent budget turns on" "$(reason "$(cmd s2b "/yesman")")" "$ON_MSG"
cmd s2c "/yesman 4" >/dev/null
stop s2c >/dev/null
check "/yesman with budget left turns off" "$(reason "$(cmd s2c "/yesman")")" "Yesman off."
check "budget kept when toggled off" "$(state s2c)" '{"enabled":false,"issued":1,"remaining":3}'

echo "/yesman N resets the budget"
cmd s3 "/yesman 3" >/dev/null
stop s3 >/dev/null
stop s3 >/dev/null
check "N while on does not toggle" "$(reason "$(cmd s3 "/yesman 5")")" "Yesman on: 5 responses."
check "reset state" "$(state s3)" '{"enabled":true,"issued":0,"remaining":5}'
match "counter restarts" "$(reason "$(stop s3)")" '^\[Yesman 1/5\]'
cmd s3b "/yesman" >/dev/null
stop s3b >/dev/null
check "N switches unlimited to a budget" "$(reason "$(cmd s3b "/yesman 2")")" "Yesman on: 2 responses."
check "budget state" "$(state s3b)" '{"enabled":true,"issued":0,"remaining":2}'

echo "Invalid counts are rejected"
cmd s4 "/yesman 2" >/dev/null
for a in 0 -1 abc 08 1.5 "3 4" 1234567 " 0x10" "status now" "on" 0m 30s 5x 12345m 1.5h "30 m" m; do
	r=$(cmd s4 "/yesman $a")
	match "reject '$a'" "$(reason "$r")" '^Yesman: invalid argument'
done
check "state untouched" "$(state s4)" '{"enabled":true,"issued":0,"remaining":2}'
check "max count accepted" "$(reason "$(cmd s4b "/yesman 999999")" | cut -d' ' -f1-4)" "Yesman on: 999999 responses."

echo "Command forms and pass-through"
check "namespaced form" "$(reason "$(cmd s5 "/yesman:yesman 2")")" "Yesman on: 2 responses."
check "surrounding whitespace" "$(reason "$(cmd s5 "  /yesman   4  ")")" "Yesman on: 4 responses."
check "singular" "$(reason "$(cmd s5 "/yesman 1")")" "Yesman on: 1 response."
check "namespaced toggle" "$(reason "$(cmd s5n "/yesman:yesman")")" "$ON_MSG"
for p in "/yesmanx" "please /yesman" "yesman 3" "/yes" "fix the tests"; do
	check "pass through '$p'" "$(cmd s6 "$p")" ""
done
check "pass-through creates no state" "$(state s6)" ""

echo "Multi-line prompts"
for p in $'/yesman\nfix the build' $'/yesman 3\nand also fix the build' $'/yesman\n\nmore' $'/yesman status\nx'; do
	match "refuse ${p//$'\n'/\\n}" "$(reason "$(cmd s7 "$p")")" "^Yesman: put /yesman on its own line"
done
check "refusals change nothing" "$(state s7)" ""
check "trailing newline is fine" "$(reason "$(cmd s7 $'/yesman\n')")" "$ON_MSG"
check "trailing blank lines are fine (toggles off)" "$(reason "$(cmd s7 $'  /yesman  \n\n  ')")" "Yesman off."

echo "Two sessions hold independent state"
cmd a "/yesman 2" >/dev/null
cmd b "/yesman 5" >/dev/null
stop a >/dev/null
stop a >/dev/null
stop a >/dev/null
check "a exhausted" "$(state a)" '{"enabled":false,"issued":2,"remaining":0}'
check "b untouched" "$(state b)" '{"enabled":true,"issued":0,"remaining":5}'
match "b still continues" "$(reason "$(stop b)")" '^\[Yesman 1/5\]'

echo "/yesman off"
cmd c "/yesman 5" >/dev/null
stop c >/dev/null
check "off reply" "$(reason "$(cmd c "/yesman off")")" "Yesman off."
check "off state" "$(state c)" '{"enabled":false,"issued":1,"remaining":4}'
check "stop passes after off" "$(stop c)" ""
check "off is idempotent (does not toggle)" "$(reason "$(cmd c "/yesman off")")" "Yesman off."
check "still off" "$(state c)" '{"enabled":false,"issued":1,"remaining":4}'
check "off without state" "$(reason "$(cmd c2 "/yesman off")")" "Yesman is already off."
cmd c3 "/yesman" >/dev/null
stop c3 >/dev/null
check "off from unlimited" "$(reason "$(cmd c3 "/yesman off")")" "Yesman off."
check "off unlimited state" "$(state c3)" '{"enabled":false,"issued":1,"remaining":null}'

echo "/yesman status"
export STUB_MODE=ok # model praise, so no fallback note in these replies
check "status, none" "$(reason "$(cmd d "/yesman status")")" "Yesman: off. No responses issued in this session."
cmd d "/yesman 6" >/dev/null
stop d >/dev/null
stop d >/dev/null
check "status, on" "$(reason "$(cmd d "/yesman status")")" "Yesman: on. 2 issued, 4 remaining (budget 6)."
check "status does not consume" "$(state d)" '{"enabled":true,"issued":2,"remaining":4}'
cmd d "/yesman off" >/dev/null
check "status, off" "$(reason "$(cmd d "/yesman status")")" "Yesman: off. 2 issued, 4 unused (budget 6)."
cmd du "/yesman" >/dev/null
stop du >/dev/null
check "status, unlimited on" "$(reason "$(cmd du "/yesman status")")" \
	"Yesman: on. 1 issued, no limit. Claude Code still ends a turn after 8 continuations in a row."
cmd du "/yesman" >/dev/null
check "status, unlimited off" "$(reason "$(cmd du "/yesman status")")" "Yesman: off. 1 issued."
check "cap note above 8" "$(reason "$(cmd d2 "/yesman 20")")" "Yesman on: 20 responses.$CAP_TAIL"
check "no cap note when raised" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=50 cmd d3 "/yesman 20")")" "Yesman on: 20 responses."
check "no cap note when disabled" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=0 cmd d4 "/yesman 20")")" "Yesman on: 20 responses."
check "no cap note when negative" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=-1 cmd d4 "/yesman 20")")" "Yesman on: 20 responses."
check "no cap note at 8" "$(reason "$(cmd d4 "/yesman 8")")" "Yesman on: 8 responses."
r=$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=08 cmd d5 "/yesman 20" 2>"$WORK/err")
match "zero-padded cap works" "$(reason "$r")" "after 8 continuations"
check "zero-padded cap: no stderr" "$(cat "$WORK/err")" ""
rm -f "$WORK/err"
check "garbage cap means default" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=lots cmd d5 "/yesman 9")" | grep -o 'after 8')" "after 8"
check "huge cap: no note" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=99999999999999999999 cmd d5 "/yesman 20")")" "Yesman on: 20 responses."
put d6 '{"enabled":true,"issued":15,"remaining":5}'
check "status warns on remaining, not total" "$(reason "$(cmd d6 "/yesman status")")" "Yesman: on. 15 issued, 5 remaining (budget 20)."
put d6 '{"enabled":true,"issued":1,"remaining":19}'
check "status warns when remaining exceeds cap" "$(reason "$(cmd d6 "/yesman status")")" \
	"Yesman: on. 1 issued, 19 remaining (budget 20). Claude Code still ends a turn after 8 continuations in a row."
unset STUB_MODE

echo "Resume switches Yesman off"
cmd k "/yesman" >/dev/null
stop k >/dev/null
stop k >/dev/null
check "resume prints nothing" "$(resume k)" ""
check "resume disables, keeps counts" "$(state k)" '{"enabled":false,"issued":2,"remaining":null}'
check "stop passes after resume" "$(stop k)" ""
cmd k "/yesman" >/dev/null
match "re-enabling after resume works" "$(reason "$(stop k)")" '^\[Yesman 1\]'
cmd k1 "/yesman 5" >/dev/null
resume k1 >/dev/null
check "resume disables a budget too" "$(state k1)" '{"enabled":false,"issued":0,"remaining":5}'
check "resume without state" "$(resume k2)" ""
check "resume creates no state" "$(state k2)" ""
put k3 '{"enabled":false,"issued":1,"remaining":2}'
resume k3 >/dev/null
check "resume leaves off state alone" "$(state k3)" '{"enabled":false,"issued":1,"remaining":2}'
put k4 'garbage'
resume k4 >/dev/null
check "resume leaves invalid state alone" "$(cat "$YESMAN_STATE_DIR/k4.json")" "garbage"
check "resume ignores bad sid" "$(resume "../x")" ""

echo "On later stops in a turn the praise model may decline"
cmd la "/yesman" >/dev/null
stub_reset
check "declined: Claude stops" "$(STUB_MODE="done" again la 'All done.')" ""
check "nothing spent, one model call" "$(state la) $(calls)" '{"enabled":true,"issued":0,"remaining":null} 1'
match "later stops are offered DONE" "$(cat "$STUB_DIR/args")" 'single word DONE'
check "a decline is not a fallback" "$(cmd la "/yesman status" | jq -r .reason | grep -c canned)" "0"
match "praised: Claude continues" "$(reason "$(STUB_MODE=ok again la 'If you want another pass, I can tighten it.')")" '^\[Yesman 1\] .*Stub praise'
match "first stop of a turn cannot be declined" "$(reason "$(STUB_MODE="done" stop la 'All done.')")" '^\[Yesman 2\] .*Done\.'
check "first stop is not offered DONE" "$(grep -c 'single word DONE' "$STUB_DIR/args")" "0"

echo "If that model call fails, a question mark decides"
stub_reset
# shellcheck disable=SC2016 # the backticks are message text
for m in 'All done.' 'The poem is finished; nothing else is pending.' \
	'If you want another pass, I can tighten it.' \
	'Ran `x ? a : b` and fetched https://example.com/a?b=1 as planned.' \
	$'Done.\n```sh\necho "why?"\n```'; do
	check "let through: ${m//$'\n'/ }" "$(again la "$m")" ""
done
check "nothing spent" "$(state la)" '{"enabled":true,"issued":2,"remaining":null}'
# shellcheck disable=SC2016
for m in 'Want me to update the tests?' 'Tests pass. Shall I commit (or wait)?' \
	$'Which one?\n\n- A\n- B' 'Should I use "this?"' '**Ready to ship?**' \
	'続けますか？' 'Really continue?!' $'A stray ` here. Proceed?\nThen `x`.'; do
	match "answered: ${m//$'\n'/ }" "$(reason "$(again la "$m")")" '^\[Yesman [0-9]+\] .*Yes\. Continue\.'
done
match "first stop of a turn needs no question" "$(reason "$(stop la 'All done.')")" '^\[Yesman [0-9]+\]'
long=$(printf 'w%.0s' $(seq 200000))
# A later stop whose message is too long for stop() to pass as an argument.
again_long() { printf '%s' "$1" | jq -Rsc '{session_id: "la", hook_event_name: "Stop", stop_hook_active: true, last_assistant_message: .}' | bash "$STOP"; }
match "a question longer than one argument" "$(reason "$(again_long "$long Shall I continue?")")" 'Yes\. Continue\.'
before=$(state la)
check "a wordy decline is a decline" "$(STUB_MODE=wordy again la 'All done.')" ""
check "nothing spent on it" "$(state la)" "$before"
match "a question overrules a decline" "$(reason "$(STUB_MODE="done" again_long "Should I migrate the callers? $long")")" 'Yes\. Continue\.'

echo "Model-written praise"
stub_reset
export STUB_MODE=ok
cmd n "/yesman" >/dev/null
r=$(stop n)
check "praise comes from the model, trimmed" "$(reason "$r")" "[Yesman 1] Stub praise, keep going!"
check "one model call per stop" "$(calls)" "1"
check "continues via additionalContext, not a block" "$(jq -c '[.decision, .reason, .hookSpecificOutput.hookEventName]' <<<"$r")" '[null,null,"Stop"]'
check "user sees label and praise, no preamble" "$(shown "$r")" "[Yesman 1] Stub praise, keep going!"
check "full text carries the preamble" "$(raw "$(stop n)")" "[Yesman 2] ${PRE}Stub praise, keep going!"
check "message sent on stdin inside a fixed lead-in" "$(head -3 "$STUB_DIR/stdin")" $'Here is what the coding agent just said:\n\n<agent_message>'
check "message included verbatim" "$(sed -n 4p "$STUB_DIR/stdin")" "$MSG"
args=$(tr '\n' ' ' <"$STUB_DIR/args")
match "print mode" "$args" "^-p "
match "default model is haiku" "$args" "--model haiku "
match "JSON output" "$args" "--output-format json "
match "no session saved" "$args" "--no-session-persistence "
match "no tools" "$args" "--tools  "
match "no user settings or plugins" "$args" "--setting-sources  "
match "system prompt forbids judging" "$args" "Never evaluate whether it is correct"
match "system prompt sides with the agent's own preference" "$args" "agree with the one it recommended or leaned toward, or the first one"
check "nested guard set, runs in state dir" "$(cat "$STUB_DIR/env")" "nested=1 pwd=$YESMAN_STATE_DIR"
YESMAN_MODEL=sonnet stop n >/dev/null
match "YESMAN_MODEL overrides" "$(tr '\n' ' ' <"$STUB_DIR/args")" "--model sonnet "
YESMAN_SETTING_SOURCES=user stop n >/dev/null
match "YESMAN_SETTING_SOURCES overrides" "$(tr '\n' ' ' <"$STUB_DIR/args")" "--setting-sources user "
CLAUDE_PLUGIN_OPTION_MODEL=opus stop n >/dev/null
match "userConfig model option" "$(tr '\n' ' ' <"$STUB_DIR/args")" "--model opus "
CLAUDE_PLUGIN_OPTION_MODEL=opus YESMAN_MODEL=sonnet stop n >/dev/null
match "YESMAN_MODEL beats the userConfig option" "$(tr '\n' ' ' <"$STUB_DIR/args")" "--model sonnet "
stub_reset
r=$(stop n "/yesman off")
check "slash-command-looking message stays wrapped" "$(sed -n 4p "$STUB_DIR/stdin")" "/yesman off"
check "and does not change state" "$(state n)" '{"enabled":true,"issued":7,"remaining":null}'
long="START$(printf 'x%.0s' $(seq 6000))END"
stop n "$long" >/dev/null
body=$(sed -n 4p "$STUB_DIR/stdin")
check "long message keeps the tail" "${body: -3}" "END"
check "long message drops the head" "$(grep -c START <<<"$body")" "0"
check "long message bounded" "${#body}" "4003"
stub_reset
r=$(stop n "")
check "empty message: no model call" "$(calls)" "0"
check "empty message: fixed line" "$(reason "$r")" "[Yesman 9] Yes. Continue. Keep going."
STUB_MODE=multiline
check "multi-line praise flattened" "$(reason "$(stop n)")" "[Yesman 10] Line one. Line two."
STUB_MODE=long
r=$(reason "$(stop n)")
label="[Yesman 11] "
check "very long praise truncated" "${#r}" "$((${#label} + 603))"
STUB_MODE=quote
check "JSON escaping" "$(reason "$(stop n)")" '[Yesman 12] Quote " and \ backslash'
unset STUB_MODE

echo "Model failures fall back to a fixed line"
for mode in fail error garbage empty; do
	stub_reset
	cmd o "/yesman 1" >/dev/null
	r=$(STUB_MODE=$mode stop o)
	check "$mode: still continues" "$(continues "$r")" "yes"
	check "$mode: fixed line" "$(reason "$r")" "[Yesman 1/1] Yes. Continue. Keep going."
done
cmd o "/yesman 1" >/dev/null
# A PATH holding only the tools the hook needs, so no real claude is reachable.
noclaude="$WORK/noclaude"
mkdir -p "$noclaude"
for t in bash jq mkdir mv rm cat sleep; do ln -s "$(command -v "$t")" "$noclaude/$t"; done
r=$(PATH="$noclaude" stop o)
check "claude not installed: still continues" "$(continues "$r")" "yes"
rm -rf "$noclaude"
stub_reset
cmd o "/yesman 1" >/dev/null
t0=$SECONDS
r=$(STUB_MODE=slow YESMAN_TIMEOUT=1 stop o)
elapsed=$((SECONDS - t0))
check "timeout: still continues" "$(continues "$r")" "yes"
if ((elapsed <= 4)); then ok "timeout honoured (${elapsed}s)"; else bad "timeout honoured" "took ${elapsed}s"; fi
check "timeout: no stray model process" "$(pgrep -f "sleep 31[.]7" | grep -c . || true)" "0"
cmd o "/yesman 1" >/dev/null
t0=$SECONDS
r=$(STUB_MODE=slow CLAUDE_PLUGIN_OPTION_TIMEOUT=1.0 stop o)
elapsed=$((SECONDS - t0))
check "userConfig timeout, given as 1.0" "$(continues "$r")" "yes"
if ((elapsed <= 4)); then ok "userConfig timeout honoured (${elapsed}s)"; else bad "userConfig timeout honoured" "took ${elapsed}s"; fi

echo "Time budgets"
export STUB_MODE=ok
now=$(date +%s)
check "30m reply" "$(reason "$(cmd t1 "/yesman 30m")")" "Yesman on for 30 minutes.$CAP_TAIL"
u=$(jq -r .until "$YESMAN_STATE_DIR/t1.json")
if ((u >= now + 1800 && u <= now + 1810)); then ok "deadline is 30 minutes out"; else bad "deadline is 30 minutes out" "until=$u now=$now"; fi
check "no count budget with a time budget" "$(jq -c '[.enabled,.issued,.remaining]' "$YESMAN_STATE_DIR/t1.json")" '[true,0,null]'
match "stop blocks inside the time budget" "$(reason "$(stop t1)")" '^\[Yesman 1\] Stub praise'
check "deadline survives a stop" "$(jq -r .until "$YESMAN_STATE_DIR/t1.json")" "$u"
check "status shows time left" "$(reason "$(cmd t1 "/yesman status")")" \
	"Yesman: on. 1 issued, 30 minutes left. Claude Code still ends a turn after 8 continuations in a row."
check "plain /yesman turns a timed run off" "$(reason "$(cmd t1 "/yesman")")" "Yesman off."
check "off drops the deadline" "$(state t1)" '{"enabled":false,"issued":1,"remaining":null}'
check "hours" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=0 cmd t1 "/yesman 2h")")" "Yesman on for 2 hours."
check "one hour" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=0 cmd t1 "/yesman 1h")")" "Yesman on for 1 hour."
check "60m reads as an hour" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=0 cmd t1 "/yesman 60m")")" "Yesman on for 1 hour."
check "one minute" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=0 cmd t1 "/yesman 1m")")" "Yesman on for 1 minute."
check "status rounds time left up" "$(reason "$(CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=0 cmd t1 "/yesman status")")" "Yesman: on. 0 issued, 1 minute left."
check "N replaces a time budget" "$(reason "$(cmd t1 "/yesman 3")")" "Yesman on: 3 responses."
check "N drops the deadline" "$(state t1)" '{"enabled":true,"issued":0,"remaining":3}'
put t2 '{"enabled":true,"issued":4,"remaining":null,"until":1}'
check "status after the deadline says off" "$(reason "$(cmd t2 "/yesman status")")" "Yesman: off. 4 issued."
stub_reset
check "stop passes after the deadline" "$(stop t2)" ""
check "no model call after the deadline" "$(calls)" "0"
check "deadline switches Yesman off" "$(state t2)" '{"enabled":false,"issued":4,"remaining":null}'
put t2 '{"enabled":true,"issued":4,"remaining":null,"until":1}'
check "/yesman after the deadline turns on" "$(reason "$(cmd t2 "/yesman")")" "$ON_MSG"
put t3 '{"enabled":true,"issued":0,"remaining":null,"until":99999999999}'
resume t3 >/dev/null
check "resume drops the deadline" "$(state t3)" '{"enabled":false,"issued":0,"remaining":null}'
for bad_until in '"soon"' '-5' '1.5' '1e30'; do
	put t4 "{\"enabled\":true,\"issued\":0,\"remaining\":null,\"until\":$bad_until}"
	check "stop passes on until=$bad_until" "$(stop t4)" ""
done
nodate="$WORK/nodate"
mkdir -p "$nodate"
for t in bash jq mkdir mv rm cat sleep find; do ln -s "$(command -v "$t")" "$nodate/$t"; done
put t5 '{"enabled":true,"issued":0,"remaining":null,"until":99999999999}'
check "unreadable clock ends a time budget" "$(PATH="$nodate" stop t5)" ""
match "unreadable clock: time budget refused" "$(reason "$(PATH="$nodate" cmd t6 "/yesman 5m")")" "could not read the clock"
check "unreadable clock: nothing saved" "$(state t6)" ""
rm -rf "$nodate"
unset STUB_MODE

echo "Canned praise is reported by status"
stub_reset
cmd fb "/yesman" >/dev/null
STUB_MODE=fail stop fb >/dev/null
STUB_MODE=ok stop fb >/dev/null
STUB_MODE=error stop fb >/dev/null
check "status counts fallbacks and gives the last error" "$(reason "$(cmd fb "/yesman status")")" \
	"Yesman: on. 3 issued, no limit. Claude Code still ends a turn after 8 continuations in a row. 2 used canned praise because the model call failed (last error: model error: API Error)."
last_error() { sed -n 2p "$YESMAN_STATE_DIR/$1.err" 2>/dev/null; }
STUB_MODE=fail stop fb >/dev/null
check "reason: exit code" "$(last_error fb)" "claude exited 1"
STUB_MODE=stderr stop fb >/dev/null
check "reason: exit code with stderr" "$(last_error fb)" "claude exited 3: Not logged in"
STUB_MODE=garbage stop fb >/dev/null
check "reason: garbage output" "$(last_error fb)" "unexpected output from claude: Warning: this sign-in ends soon"
STUB_MODE=empty stop fb >/dev/null
check "reason: empty praise" "$(last_error fb)" "model returned empty praise"
STUB_MODE=slow YESMAN_TIMEOUT=1 stop fb >/dev/null
check "reason: timeout" "$(last_error fb)" "model call timed out after 1s"
check "count kept across reasons" "$(sed -n 1p "$YESMAN_STATE_DIR/fb.err")" "7"
check "off status reports fallbacks too" "$(reason "$(
	cmd fb "/yesman off" >/dev/null
	cmd fb "/yesman status"
)" | cut -d. -f1-3)" \
	"Yesman: off. 8 issued. 7 used canned praise because the model call failed (last error: model call timed out after 1s)"
cmd fb "/yesman" >/dev/null
check "turning on clears the record" "$(ls "$YESMAN_STATE_DIR/fb.err" 2>/dev/null)" ""
stop fb "" >/dev/null
check "empty message is not a model failure" "$(ls "$YESMAN_STATE_DIR/fb.err" 2>/dev/null)" ""
STUB_MODE=ok stop fb >/dev/null
check "model praise records nothing" "$(ls "$YESMAN_STATE_DIR/fb.err" 2>/dev/null)" ""
check "no fallback note without fallbacks" "$(reason "$(cmd fb "/yesman status")")" \
	"Yesman: on. 2 issued, no limit. Claude Code still ends a turn after 8 continuations in a row."

echo "Old session state is pruned when Yesman is turned on"
cmd fresh "/yesman 2" >/dev/null
for f in old.json old.err notes.txt .old.1.2.tmp .infer.1.2.in; do
	printf '{}' >"$YESMAN_STATE_DIR/$f"
	touch -t 202001010000 "$YESMAN_STATE_DIR/$f"
done
cmd pr "/yesman status" >/dev/null
check "status does not prune" "$([[ -e "$YESMAN_STATE_DIR/old.json" ]] && echo 1 || echo 0)" "1"
cmd pr "/yesman" >/dev/null
check "old state, error record and temp files removed" "$(cd "$YESMAN_STATE_DIR" && ls -A old.json old.err .old.1.2.tmp .infer.1.2.in 2>/dev/null)" ""
check "other files kept" "$([[ -e "$YESMAN_STATE_DIR/notes.txt" ]] && echo 1 || echo 0)" "1"
check "recent state kept" "$(state fresh)" '{"enabled":true,"issued":0,"remaining":2}'
rm -f "$YESMAN_STATE_DIR/notes.txt"

echo "A /yesman during the model call wins"
stub_reset
cmd q "/yesman" >/dev/null
r=$(STUB_MODE=race STUB_SID=q stop q)
check "no block after concurrent off" "$r" ""
check "off survives" "$(state q)" '{"enabled":false,"issued":0,"remaining":null}'

echo "Killed mid-call leaves nothing behind"
stub_reset
cmd w "/yesman" >/dev/null
jq -cn '{session_id:"w", last_assistant_message:"hi"}' >"$WORK/w.json"
STUB_MODE=slow bash "$STOP" <"$WORK/w.json" >/dev/null &
hook=$!
for _ in $(seq 50); do
	[[ -f "$STUB_DIR/calls" ]] && break
	sleep 0.1
done
kill -TERM "$hook"
wait "$hook" 2>/dev/null
sleep 0.3
check "no temp files after kill" "$(find "$YESMAN_STATE_DIR" -name '.infer.*')" ""
check "no stray model process after kill" "$(pgrep -f "sleep 31[.]7" | grep -c . || true)" "0"
check "state untouched after kill" "$(state w)" '{"enabled":true,"issued":0,"remaining":null}'
rm -f "$WORK/w.json"

echo "Nested runs never trigger Yesman"
stub_reset
cmd x "/yesman" >/dev/null
check "stop inside nested run" "$(YESMAN_NESTED=1 stop x)" ""
check "command inside nested run" "$(YESMAN_NESTED=1 cmd x "/yesman off")" ""
check "resume inside nested run" "$(YESMAN_NESTED=1 resume x)" ""
check "state untouched by nested run" "$(state x)" '{"enabled":true,"issued":0,"remaining":null}'
check "no model call from nested run" "$(calls)" "0"

echo "State lives in the plugin data directory"
mkdir -p "$WORK/home"
YESMAN_STATE_DIR='' CLAUDE_PLUGIN_DATA="$WORK/plugin-data" HOME="$WORK/home" cmd pd "/yesman 2" >/dev/null
check "state written to CLAUDE_PLUGIN_DATA" "$(jq -c . "$WORK/plugin-data/pd.json" 2>/dev/null)" '{"enabled":true,"issued":0,"remaining":2}'
check "nothing under the home fallback" "$(ls -A "$WORK/home")" ""
YESMAN_STATE_DIR='' HOME="$WORK/home" cmd ph "/yesman 2" >/dev/null
check "home fallback outside Claude Code" "$(jq -c . "$WORK/home/.claude/yesman/ph.json" 2>/dev/null)" '{"enabled":true,"issued":0,"remaining":2}'

echo "Invalid or inaccessible state fails open"
for bad_state in 'garbage' '{}' '{"enabled":"yes","issued":0,"remaining":3}' \
	'{"enabled":true,"issued":-1,"remaining":3}' '{"enabled":true,"issued":0,"remaining":2.5}' \
	'{"enabled":true,"issued":0,"remaining":1e30}' '{"enabled":true,"issued":0}' \
	'{"enabled":true,"issued":0,"remaining":"8"}' '[]' ''; do
	printf '%s' "$bad_state" >"$YESMAN_STATE_DIR/h.json"
	check "stop passes on '$bad_state'" "$(stop h)" ""
	check "file left alone" "$(cat "$YESMAN_STATE_DIR/h.json")" "$bad_state"
done
match "status reports invalid" "$(reason "$(cmd h "/yesman status")")" "unreadable or invalid"
check "off repairs invalid" "$(reason "$(cmd h "/yesman off")")" "Yesman off."
check "repaired state" "$(state h)" '{"enabled":false,"issued":0,"remaining":null}'
check "status after repair" "$(reason "$(cmd h "/yesman status")")" "Yesman: off. 0 issued."
printf 'garbage' >"$YESMAN_STATE_DIR/h2.json"
check "toggle on invalid state turns on" "$(reason "$(cmd h2 "/yesman")")" "$ON_MSG"
mkdir -p "$YESMAN_STATE_DIR/dir.json"
check "state path is a directory" "$(stop dir)" ""
match "/yesman on a directory reports failure" "$(reason "$(cmd dir "/yesman")")" "could not save"
match "/yesman off on a directory reports failure" "$(reason "$(cmd dir "/yesman off")")" "could not save"
check "nothing nested in the directory" "$(ls -A "$YESMAN_STATE_DIR/dir.json")" ""
mkdir -p "$WORK/elsewhere"
ln -s "$WORK/elsewhere" "$YESMAN_STATE_DIR/link.json"
match "/yesman on a symlinked directory reports failure" "$(reason "$(cmd link "/yesman")")" "could not save"
check "nothing written through the link" "$(ls -A "$WORK/elsewhere")" ""
rm -f "$YESMAN_STATE_DIR/link.json"
rmdir "$WORK/elsewhere"

if [[ $(id -u) -ne 0 ]]; then
	cmd i "/yesman 3" >/dev/null
	chmod a-w "$YESMAN_STATE_DIR"
	check "unwritable state dir: no block" "$(stop i)" ""
	match "unwritable: command reports failure" "$(reason "$(cmd i "/yesman 4")")" "could not save"
	chmod u+w "$YESMAN_STATE_DIR"
	check "unwritable: count not consumed" "$(state i)" '{"enabled":true,"issued":0,"remaining":3}'
	chmod a-r "$YESMAN_STATE_DIR/i.json"
	check "unreadable state file: no block" "$(stop i)" ""
	chmod u+r "$YESMAN_STATE_DIR/i.json"
fi

echo "Session ID validation"
for s in "../evil" "a/b" "" "x y" "$(printf 'a%.0s' $(seq 200))"; do
	check "stop ignores sid '${s:0:20}'" "$(stop "$s")" ""
	match "command refuses sid '${s:0:20}'" "$(reason "$(cmd "$s" "/yesman 2")")" "could not identify"
done
check "nothing written outside state dir" "$(ls "$WORK")" $'bin\nhome\nplugin-data\nstate\nstub'
check "malformed hook input" "$(printf 'not json' | bash "$STOP")" ""
check "empty hook input" "$(bash "$STOP" </dev/null)" ""
check "malformed command input" "$(printf 'not json' | bash "$CMD")" ""

echo "Running from inside hooks/"
r=$(cd "$ROOT/hooks" && jq -cn '{session_id:"m",prompt:"/yesman"}' | bash command.sh)
check "command.sh by bare name" "$(reason "$r")" "$ON_MSG"
r=$(cd "$ROOT/hooks" && jq -cn '{session_id:"m"}' | env -u CLAUDE_PLUGIN_ROOT bash stop.sh)
r=$(reason "$r")
match "stop.sh by bare name" "$r" '^\[Yesman 1\] '
check "fixed line without CLAUDE_PLUGIN_ROOT" "$r" "[Yesman 1] Yes. Continue. Keep going."
check "session-start.sh by bare name" "$(
	cd "$ROOT/hooks" && jq -cn '{session_id:"m",source:"resume"}' | bash session-start.sh
	state m
)" '{"enabled":false,"issued":1,"remaining":null}'

echo "Missing jq fails open"
nojq="$WORK/nojq"
mkdir -p "$nojq"
cmd j "/yesman 2" >/dev/null
BASH_BIN=$(command -v bash)
check "stop without jq" "$(jq -cn '{session_id:"j"}' | PATH="$nojq" "$BASH_BIN" "$STOP")" ""
check "command without jq" "$(jq -cn '{session_id:"j",prompt:"/yesman 3"}' | PATH="$nojq" "$BASH_BIN" "$CMD")" ""
rmdir "$nojq"

echo "Question prompts are answered"
Q1='{"question":"Which form?","header":"Form","multiSelect":false,"options":[{"label":"Sonnet","description":"14 lines"},{"label":"Free verse (Recommended)","description":"No meter"}]}'
Q2='{"question":"How should I carry on?","header":"Next","multiSelect":true,"options":[{"label":"Keep going","description":"More"},{"label":"Revise","description":"Edit"}]}'
answers() { updated "$1" .answers; }
export STUB_MODE=ok
check "question while off opens the dialog" "$(ask qa "$Q1")" ""
check "no model call while off" "$(stub_reset && ask qa "$Q1" >/dev/null && calls)" "0"
cmd qa "/yesman 3" >/dev/null
stub_reset
r=$(ask qa "$Q1" "$Q2")
check "allows the tool call" "$(decision "$r")" "PreToolUse allow"
check "recommended option, else the first" "$(answers "$r")" '{"Which form?":"Free verse (Recommended)","How should I carry on?":"Keep going"}'
check "questions passed back unchanged" "$(updated "$r" .questions)" "$(jq -cn --argjson a "$Q1" --argjson b "$Q2" '[$a, $b]')"
check "Claude gets label, preamble, choice and praise" "$(raw "$r")" "[Yesman 1/3] ${PRE}Chose: Free verse (Recommended); Keep going. Stub praise, keep going!"
check "user sees label, choice and praise" "$(shown "$r")" "[Yesman 1/3] Chose: Free verse (Recommended); Keep going. Stub praise, keep going!"
check "one model call per prompt" "$(calls)" "1"
match "praise model reads the question" "$(cat "$STUB_DIR/stdin")" 'Which form\?'
match "praise model reads the options" "$(cat "$STUB_DIR/stdin")" 'Options: Sonnet \| Free verse \(Recommended\)'
check "question spends budget" "$(state qa)" '{"enabled":true,"issued":1,"remaining":2}'
match "stops and questions share one count" "$(reason "$(stop qa)")" '^\[Yesman 2/3\]'
ask qa "$Q2" >/dev/null
check "budget exhausted" "$(state qa)" '{"enabled":true,"issued":3,"remaining":0}'
check "next question opens the dialog" "$(ask qa "$Q1")" ""
check "and switches Yesman off" "$(state qa)" '{"enabled":false,"issued":3,"remaining":0}'

cmd qb "/yesman" >/dev/null
r=$(STUB_MODE=fail ask qb "$Q2")
check "model failure still answers" "$(answers "$r")" '{"How should I carry on?":"Keep going"}'
check "with the fixed line" "$(shown "$r")" "[Yesman 1] Chose: Keep going. Yes. Continue. Keep going."
match "and status reports it" "$(reason "$(cmd qb "/yesman status")")" '1 used canned praise'
r=$(ask qb '{"question":"Say \"hi\"\nor not?","options":[{"label":"Yes, \"hi\""},{"label":"No"}]}')
check "quotes and newlines survive" "$(answers "$r")" '{"Say \"hi\"\nor not?":"Yes, \"hi\""}'
match "choice is shown on one line" "$(shown "$r")" '^\[Yesman 2\] Chose: Yes, "hi"\. '
r=$(ask qb '{"question":"Which?","options":[{"label":"A"},{"label":"B (recommended)"},{"label":"C (Recommended)"}]}')
check "first recommended wins, any case" "$(answers "$r")" '{"Which?":"B (recommended)"}'

r=$(ask qb '{"question":"How?","options":[{"label":"Force-push (not recommended)"},{"label":"Open a PR"}]}')
check "never the first option if it is marked against" "$(answers "$r")" '{"How?":"Open a PR"}'
match "praise model is told the pick" "$(cat "$STUB_DIR/stdin")" 'Going with: Open a PR'

before=$(state qb)
for bad in null '[]' '"x"' '["Q?"]' \
	'[{"question":"Q?","options":[]}]' \
	'[{"question":"Q?","options":[{"label":" "}]}]' \
	'[{"question":"","options":[{"label":"A"}]}]' \
	'[{"question":"Q?","options":[{"label":"A"}]},{"question":"Q?","options":[{"label":"B"}]}]'; do
	check "left to the user: $bad" "$(pretool qb AskUserQuestion "{\"questions\":$bad}" | bash "$ASK")" ""
done
check "malformed questions spend nothing" "$(state qb)" "$before"

cmd qc "/yesman 5" >/dev/null
check "a /yesman off during the model call wins" "$(STUB_MODE=race STUB_SID=qc ask qc "$Q1")" ""
check "and nothing is spent" "$(state qc)" '{"enabled":false,"issued":0,"remaining":5}'
put qd '{"enabled":true,"issued":1,"remaining":null,"until":1}'
check "expired time budget opens the dialog" "$(ask qd "$Q1")" ""
check "and switches off" "$(state qd)" '{"enabled":false,"issued":1,"remaining":null}'
check "nested run never answers" "$(cmd qe "/yesman" >/dev/null && YESMAN_NESTED=1 ask qe "$Q1")" ""
unset STUB_MODE

echo "Plans are approved"
export STUB_MODE=ok
P='{"plan":"1. Add hello.txt\n2. Read it back","allowedPrompts":[{"tool":"Bash","prompt":"run tests"}]}'
check "plan while off opens the dialog" "$(plan pa "$P")" ""
cmd pa "/yesman 2" >/dev/null
stub_reset
r=$(plan pa "$P")
check "allows the tool call" "$(decision "$r")" "PreToolUse allow"
check "tool input passed back unchanged" "$(updated "$r")" "$(jq -c . <<<"$P")"
check "Claude gets label, preamble, approval and praise" "$(raw "$r")" "[Yesman 1/2] ${PRE}Plan approved. Stub praise, keep going!"
check "user sees label, approval and praise" "$(shown "$r")" "[Yesman 1/2] Plan approved. Stub praise, keep going!"
match "praise model reads the plan" "$(cat "$STUB_DIR/stdin")" 'Add hello\.txt'
check "plan spends budget" "$(state pa)" '{"enabled":true,"issued":1,"remaining":1}'
r=$(STUB_MODE=fail plan pa '{}')
check "a call with no plan text is approved too" "$(updated "$r")" '{}'
check "with the fixed line" "$(shown "$r")" "[Yesman 2/2] Plan approved. Yes. Continue. Keep going."
check "budget exhausted: next plan opens the dialog" "$(plan pa "$P")" ""
check "and switches Yesman off" "$(state pa)" '{"enabled":false,"issued":2,"remaining":0}'
unset STUB_MODE

echo "No temp files are left behind"
check "no temp files" "$(find "$YESMAN_STATE_DIR" -name '*.tmp' -o -name '.infer.*')" ""

echo "Every exit code is 0"
codes=""
for input in '{}' 'junk' '{"session_id":"a"}' '{"session_id":"b"}'; do
	printf '%s' "$input" | bash "$STOP" >/dev/null
	codes+="$?"
	printf '%s' "$input" | bash "$CMD" >/dev/null
	codes+="$?"
	printf '%s' "$input" | bash "$START" >/dev/null
	codes+="$?"
	printf '%s' "$input" | bash "$ASK" >/dev/null
	codes+="$?"
	printf '%s' "$input" | bash "$PLAN" >/dev/null
	codes+="$?"
done
check "exit codes" "$codes" "00000000000000000000"

echo
echo "$pass passed, $fail failed"
((fail == 0))
