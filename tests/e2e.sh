#!/usr/bin/env bash
# Yesman end-to-end test. Run: bash tests/e2e.sh
#
# Unlike tests/run.sh, this starts a real headless Claude Code session with the
# plugin loaded from this checkout, so it needs the `claude` CLI, a login and
# network access, and it spends a few Haiku calls. The session loads no
# settings and no tools, and its state goes to a temp directory.
#
# It sends "/yesman 2", a prompt that ends in a question, and "/yesman status",
# then checks that Yesman answered the question and let the finished reply stop.
set -u

ROOT=$(cd "${BASH_SOURCE[0]%/*}/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/yesman-e2e.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
export YESMAN_STATE_DIR="$WORK/state"
unset YESMAN_NESTED
out="$WORK/out.jsonl"

msg() { jq -cn --arg t "$1" '{type: "user", message: {role: "user", content: $t}}'; }

(
	cd "$WORK" || exit 1
	{
		msg "/yesman 2"
		msg "Write a haiku about caching and ask me whether I want another one. If I say yes, write one more and end with the single sentence: That is all. Ask nothing after it."
		msg "/yesman status"
	} | claude -p --plugin-dir "$ROOT" --model haiku --setting-sources "" --strict-mcp-config \
		--tools "" --no-session-persistence --input-format stream-json --output-format stream-json \
		--verbose --include-hook-events >"$out" 2>"$WORK/err"
) || {
	echo "claude exited with an error:"
	head -c 2000 "$WORK/err"
	exit 1
}

echo "Transcript"
jq -r '
  if .type == "assistant" then
    [.message.content[]? | select(.type == "text") | .text] | join(" ")
    | select(length > 0) | "  Claude: " + gsub("\n"; " / ")
  elif .type == "result" and .num_turns == 0 then "  Command: " + (.result | gsub("\n+"; " "))
  elif .type == "system" and .subtype == "hook_response" then
    (.stdout | fromjson? | .systemMessage // empty) | "  " + .
  else empty end' "$out"
echo

pass=0 fail=0
check() {
	if [[ "$2" == "$3" ]]; then
		pass=$((pass + 1))
		printf '  ok   %s\n' "$1"
	else
		fail=$((fail + 1))
		printf '  FAIL %s\n       expected [%s] got [%s]\n' "$1" "$3" "$2"
	fi
}

# What one hook event printed, as JSON; nothing for hooks that printed nothing.
hook_output() {
	jq -c --arg e "$1" 'select(.type == "system" and .subtype == "hook_response" and .hook_event == $e)
    | .stdout | fromjson?' "$out"
}
replies=$(hook_output UserPromptSubmit | jq -r '.reason // empty')
labels=$(hook_output Stop | jq -r '.hookSpecificOutput.additionalContext // empty | capture("^(?<l>\\[Yesman [^]]*\\])").l')

# A fallback to canned praise would add a note to the status reply and fail
# that check, so model-written praise needs no check of its own.
echo "Checks"
check "/yesman 2 turns Yesman on" "$(sed -n 1p <<<"$replies")" "Yesman on: 2 responses."
check "the question is answered, the finished reply is not" "$(tr '\n' ' ' <<<"$labels")" "[Yesman 1/2] "
check "Claude kept going after the response" \
	"$(jq -s '[.[] | select(.type == "assistant") | select(any(.message.content[]?; .type == "text" and (.text | length > 0)))] | length >= 2' "$out")" "true"
check "/yesman status reports the unspent budget" "$(sed -n 2p <<<"$replies")" "Yesman: on. 1 issued, 1 remaining (budget 2)."
check "state on disk" "$(jq -c . "$YESMAN_STATE_DIR"/*.json 2>/dev/null)" '{"enabled":true,"issued":1,"remaining":1}'

echo
echo "$pass passed, $fail failed"
((fail == 0))
