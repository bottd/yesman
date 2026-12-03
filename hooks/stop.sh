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
trap yesman_cleanup EXIT
trap 'exit 0' INT TERM HUP
yesman_init || exit 0

sid=$(yesman_field session_id)
yesman_valid_sid "$sid" || exit 0

# Missing (1) or invalid (2) state: allow the stop.
state=$(yesman_read_state "$sid") || exit 0
read -r enabled issued remaining until <<<"$state"

[[ "$enabled" == true ]] || exit 0

# Count or time budget used up: switch off and let this stop through.
if [[ "$remaining" == 0 ]] || yesman_expired "$until"; then
	yesman_write_state "$sid" false "$issued" "$remaining"
	exit 0
fi

infer_error=
if yesman_infer "$(yesman_field last_assistant_message)"; then
	praise=$YESMAN_PRAISE
else
	infer_error=$YESMAN_INFER_ERROR
	praise=$YESMAN_FALLBACK
fi

# The model call takes seconds. If the user ran /yesman (off, toggle, or a new
# budget) meanwhile, their command wins: don't continue, don't write.
[[ "$(yesman_read_state "$sid")" == "$state" ]] || exit 0

issued=$((issued + 1))
if [[ "$remaining" == - ]]; then
	label="$issued"
else
	remaining=$((remaining - 1))
	label="$issued/$((issued + remaining))"
fi

# Claude gets the preamble; the user sees just the label and the praise.
out=$(jq -cn --arg ctx "[Yesman $label] $YESMAN_PREAMBLE $praise" \
	--arg shown "[Yesman $label] $praise" \
	'{hookSpecificOutput: {hookEventName: "Stop", additionalContext: $ctx}, systemMessage: $shown}' \
	2>/dev/null) || exit 0
[[ -n "$out" ]] || exit 0

# Persist before emitting. If the write fails, do not continue.
yesman_write_state "$sid" true "$issued" "$remaining" "$until" || exit 0
# Shown by /yesman status, so canned praise is never a silent downgrade.
[[ -n "$infer_error" ]] && yesman_note_fallback "$sid" "$infer_error"

printf '%s\n' "$out"
exit 0
