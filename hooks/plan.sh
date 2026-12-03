#!/usr/bin/env bash
# Yesman plan hook (PreToolUse, matcher ExitPlanMode). While Yesman is on,
# approves Claude's plan so the approval dialog never opens. Any internal
# failure exits 0 with no output, so the dialog opens (fail-open).

# shellcheck source=lib.sh
case "${BASH_SOURCE[0]}" in */*) _d="${BASH_SOURCE[0]%/*}" ;; *) _d=. ;; esac
. "$_d/lib.sh" 2>/dev/null || exit 0
yesman_start || exit 0

# The ask goes last: the praise model reads only the end of a long plan.
plan=$(printf '%s' "$YESMAN_INPUT" | jq -r '.tool_input.plan | strings' 2>/dev/null)
yesman_take "$plan"$'\n\nThat is my plan. Shall I start on it?' "Plan approved." || exit 0

yesman_allow '{}'
exit 0
