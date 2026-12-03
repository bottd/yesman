#!/usr/bin/env bash
# Yesman command handler (UserPromptSubmit hook).
#
# Intercepts "/yesman ..." prompts, updates session state, and blocks the
# prompt so the model never sees it. The command therefore runs
# deterministically, and its own turn never triggers a continuation.
# Any other prompt passes through untouched.

# shellcheck source=lib.sh
case "${BASH_SOURCE[0]}" in */*) _d="${BASH_SOURCE[0]%/*}" ;; *) _d=. ;; esac
. "$_d/lib.sh" 2>/dev/null || exit 0
# Without jq the prompt falls through to skills/yesman/SKILL.md, which tells
# the user that nothing changed.
yesman_init || exit 0

# This runs on every prompt, so reject the rest before doing any other work.
prompt=$(yesman_field prompt)
re='^[[:space:]]*/(yesman:)?yesman([[:space:]]+(.*))?$'
[[ "$prompt" =~ $re ]] || exit 0
args=$(yesman_trim "${BASH_REMATCH[3]}")
prompt=$(yesman_trim "$prompt")

reply() {
	jq -cn --arg reason "$1" '{decision: "block", reason: $reason}'
	exit 0
}

# "/yesman" followed by more lines: the extra text can't be both a command
# argument and a message, so refuse loudly rather than guess.
if [[ "$prompt" == *$'\n'* ]]; then
	reply "Yesman: put /yesman on its own line. Nothing was sent to Claude and nothing changed."
fi

sid=$(yesman_field session_id)
yesman_valid_sid "$sid" || reply "Yesman: could not identify this session. Nothing changed."

usage='Usage: /yesman [N | 30m | 2h | off | status]. Plain /yesman toggles; N is a number of responses, 30m or 2h a time budget.'

# Claude Code ends a turn after this many Stop-hook continuations in a row.
# 0 means no cap: disabled (zero or negative) or too large to ever be reached.
cap="${CLAUDE_CODE_STOP_HOOK_BLOCK_CAP:-8}"
if [[ "$cap" =~ ^-[0-9]+$|^[0-9]{10,}$ ]]; then
	cap=0
elif [[ "$cap" =~ ^[0-9]+$ ]]; then
	cap=$((10#$cap)) # tolerate leading zeros
else
	cap=8
fi

# cap_line says the cap still ends a turn and lift_hint how to remove it; both
# are empty without a cap. unlimited_note says what bounds a run with no budget.
cap_line='' lift_hint=''
unlimited_note=' With CLAUDE_CODE_STOP_HOOK_BLOCK_CAP disabled, nothing else stops it: Claude keeps going until you run /yesman off.'
if ((cap > 0)); then
	cap_line=" Claude Code still ends a turn after $cap continuations in a row."
	lift_hint=' To lift that, start Claude Code with CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=0.'
	unlimited_note=$cap_line
fi

# Prints its second argument when a budget of N responses exceeds the cap.
over_cap() {
	((cap > 0 && $1 > cap)) && printf '%s' "$2"
}

# "90 minutes", "1 hour", "2 hours".
duration() {
	local n=$1 unit=minute
	((n % 60 == 0)) && {
		n=$((n / 60))
		unit=hour
	}
	((n == 1)) || unit+=s
	printf '%d %s' "$n" "$unit"
}

fallback_note() {
	yesman_fallbacks "$sid" || return 0
	printf ' %d used canned praise because the model call failed' "$YESMAN_FB_COUNT"
	if [[ -n "$YESMAN_FB_LAST" ]]; then
		printf ' (last error: %s).' "$YESMAN_FB_LAST"
	else
		printf '.'
	fi
}

turn_on() { # args: count budget, minutes ("-" for none; at most one is set)
	local until=- now
	if [[ "$2" != - ]]; then
		now=$(yesman_now) || reply "Yesman: could not read the clock, so a time budget can't be set. Nothing changed."
		until=$((now + $2 * 60))
	fi
	yesman_prune
	yesman_write_state "$sid" true 0 "$1" "$until" ||
		reply "Yesman: could not save session state. Nothing changed."
	rm -f "$(yesman_err_path "$sid")" 2>/dev/null
	if [[ "$2" != - ]]; then
		reply "Yesman on for $(duration "$2").$cap_line$lift_hint"
	elif [[ "$1" == - ]]; then
		reply "Yesman on. Every stop gets praise until you run /yesman again.$unlimited_note$lift_hint"
	elif (($1 == 1)); then
		reply "Yesman on: 1 response."
	else
		reply "Yesman on: $1 responses.$(over_cap "$1" "$cap_line$lift_hint")"
	fi
}

# Keeps the counts. Invalid state (rc 2) is replaced with a clean "off".
turn_off() {
	((rc == 1)) && reply "Yesman is already off."
	yesman_write_state "$sid" false "$issued" "$remaining" ||
		reply "Yesman: could not save session state. Continuations may still be issued."
	reply "Yesman off."
}

# rc: 0 state read, 1 no state yet, 2 state unreadable or invalid.
state=$(yesman_read_state "$sid")
rc=$?
active=false issued=0 remaining=-
if ((rc == 0)); then
	read -r enabled issued remaining until <<<"$state"
	[[ "$enabled" == true && "$remaining" != 0 ]] && ! yesman_expired "$until" && active=true
fi

if [[ -z "$args" ]]; then
	if [[ $active == true ]]; then turn_off; else turn_on - -; fi

elif [[ "$args" =~ ^[1-9][0-9]{0,5}$ ]]; then
	turn_on "$args" -

elif [[ "$args" =~ ^([1-9][0-9]{0,3})([mh])$ ]]; then
	minutes=${BASH_REMATCH[1]}
	[[ "${BASH_REMATCH[2]}" == h ]] && minutes=$((minutes * 60))
	turn_on - "$minutes"

elif [[ "$args" == off ]]; then
	turn_off

elif [[ "$args" == status ]]; then
	case $rc in
	1) reply "Yesman: off. No responses issued in this session." ;;
	2) reply "Yesman: session state is unreadable or invalid, so Yesman is inactive. Run /yesman to reset it." ;;
	esac
	fb=$(fallback_note)
	if [[ $active != true ]]; then
		if [[ "$remaining" == - ]]; then
			reply "Yesman: off. $issued issued.$fb"
		fi
		reply "Yesman: off. $issued issued, $remaining unused (budget $((issued + remaining))).$fb"
	elif [[ "$until" != - ]]; then
		now=$(yesman_now) || now=$until
		left=$(((until - now + 59) / 60))
		reply "Yesman: on. $issued issued, $(duration "$left") left.$cap_line$fb"
	elif [[ "$remaining" == - ]]; then
		reply "Yesman: on. $issued issued, no limit.$unlimited_note$fb"
	else
		reply "Yesman: on. $issued issued, $remaining remaining (budget $((issued + remaining))).$(over_cap "$remaining" "$cap_line")$fb"
	fi

else
	reply "Yesman: invalid argument \"$args\". $usage"
fi
