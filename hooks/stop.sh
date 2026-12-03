#!/usr/bin/env bash
# Yesman Stop hook. While Yesman is on, continues the turn with model-written
# praise, or a fixed line if the model call fails. Any internal failure exits 0
# with no output, so the agent stops normally (fail-open).
#
# Praise goes out as additionalContext, not a decision:"block" reason: a block
# is shown as an error, and in live runs Claude dismissed blocked praise as "not
# the user's approval" about half the time.

# shellcheck source=lib.sh
case "${BASH_SOURCE[0]}" in */*) _d="${BASH_SOURCE[0]%/*}" ;; *) _d=. ;; esac
. "$_d/lib.sh" 2>/dev/null || exit 0
yesman_start || exit 0

# Once Yesman has replied in a turn, Claude Code sets stop_hook_active on every
# later stop of that turn. On those the praise model may decline: a finished
# Claude has nothing to answer and would restate "done" until the cap.
[[ "$(yesman_field stop_hook_active)" == true ]] && YESMAN_MAY_DECLINE=1

yesman_take "$(yesman_field last_assistant_message)" || exit 0

out=$(jq -cn --arg ctx "$YESMAN_CTX" --arg shown "$YESMAN_SHOWN" \
	'{hookSpecificOutput: {hookEventName: "Stop", additionalContext: $ctx}, systemMessage: $shown}' \
	2>/dev/null) || exit 0
yesman_emit "$out"
exit 0
