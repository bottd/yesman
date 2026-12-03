#!/usr/bin/env bash
# Yesman question hook (PreToolUse, matcher AskUserQuestion). While Yesman is
# on, answers Claude's multiple-choice prompts so the dialog never opens. Any
# internal failure exits 0 with no output, so the dialog opens (fail-open).
#
# This script makes the pick, so text Claude quoted into the question cannot
# steer it. It takes the option marked "(Recommended)", else the first one not
# marked "not recommended". The praise model only writes the praise.

# shellcheck source=lib.sh
case "${BASH_SOURCE[0]}" in */*) _d="${BASH_SOURCE[0]%/*}" ;; *) _d=. ;; esac
. "$_d/lib.sh" 2>/dev/null || exit 0
yesman_start || exit 0

# jq prints the answers object on line 1, the picks on line 2, and then the
# text for the praise model. It fails unless the input is a list of distinct,
# well-formed questions.
parsed=$(printf '%s' "$YESMAN_INPUT" | jq -r '
  def text: type == "string" and test("\\S");
  .tool_input.questions
  | if type == "array" and length > 0 then . else error("no questions") end
  | map(
      if type == "object" and (.question | text)
         and (.options | type == "array" and length > 0)
         and all(.options[]; type == "object" and (.label | text))
      then {question, labels: [.options[].label]}
      else error("bad question") end
      | .pick = (first(.labels[] | select(test("\\(recommended\\)"; "i")))
                 // first(.labels[] | select(test("not recommended"; "i") | not))
                 // .labels[0]))
  | if (map(.question) | unique | length) == length then . else error("duplicate") end
  | ({answers: (map({key: .question, value: .pick}) | from_entries)} | tojson),
    (map(.pick) | join("; ") | gsub("\\s+"; " ")),
    (map("\(.question)\nOptions: \(.labels | join(" | "))\nGoing with: \(.pick)") | join("\n\n"))
' 2>/dev/null) || exit 0
answers=${parsed%%$'\n'*}
rest=${parsed#*$'\n'}
picks=${rest%%$'\n'*}
text=${rest#*$'\n'}

yesman_take "$text" "Chose: $picks." || exit 0
yesman_allow "$answers"
exit 0
