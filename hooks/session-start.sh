#!/usr/bin/env bash
# Yesman SessionStart hook (matcher: resume).
#
# A resumed session keeps its session ID, so any unused budget would start
# continuing again without warning. Switch it off; the counts are kept so
# /yesman status still shows what happened. Prints nothing: SessionStart
# stdout would be added to Claude's context.

# shellcheck source=lib.sh
case "${BASH_SOURCE[0]}" in */*) _d="${BASH_SOURCE[0]%/*}" ;; *) _d=. ;; esac
. "$_d/lib.sh" 2>/dev/null || exit 0
yesman_init || exit 0

sid=$(yesman_field session_id)
yesman_valid_sid "$sid" || exit 0

state=$(yesman_read_state "$sid") || exit 0
read -r enabled issued remaining _ <<<"$state"
[[ "$enabled" == true ]] || exit 0

yesman_write_state "$sid" false "$issued" "$remaining" >/dev/null 2>&1
exit 0
