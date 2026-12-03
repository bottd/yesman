# How Yesman works

```mermaid
flowchart TD
    stop([Claude tries to stop]) --> on{Yesman on?}
    on -- no --> done([Claude stops])
    on -- yes --> budget{Budget left?}
    budget -- no --> off[Yesman switches itself off] --> done
    budget -- yes --> call["Send Claude's last message to Haiku"]
    call -- reply --> praise["Model-written praise"]
    call -- "fails or times out" --> fallback["Yes. Continue. Keep going."]
    praise --> cont["Turn continues with [Yesman 1] ..."]
    fallback --> cont
    cont --> work[Claude keeps working] --> stop
```

## The praise

On each stop, a hook sends the last 4,000 characters of Claude's message to `claude -p --model haiku`, with no tools and none of your settings loaded. That model is told to praise, say yes, and never evaluate. Its reply goes back to Claude with a note that you turned Yesman on to answer for you, and you see it as `Stop says: [Yesman 1] ...`.

- If the model call fails, Yesman continues with `Yes. Continue. Keep going.` instead. `/yesman status` shows how often that happened and why. If the cause is a login that lives only in your user settings, set `YESMAN_SETTING_SOURCES=user`.
- If anything else goes wrong inside Yesman, Claude stops normally.

## Questions and plans

In plan mode Claude pauses to have its plan approved. Yesman approves it before the dialog opens.

Claude also pauses to ask multiple-choice questions, and Yesman answers those the same way. For every question it picks the option Claude marked `(Recommended)`, or else the first one not marked "not recommended". Yesman makes that pick itself and tells the praise model, which only writes the praise.

You see `[Yesman 1] Plan approved.` or `[Yesman 1] Chose: ...`, followed by the praise.

## What stops it

You, a budget, and Claude Code itself: it ends the turn after 8 Stop-hook continuations in a row. A tool call resets that count, so an agent that is doing work can go far past 8. Questions and plans are tool calls too, so an agent that keeps asking is bounded only by a budget.

To change the cap, set it before starting Claude Code:

```sh
export CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=50   # 0 removes it
```

**With the cap removed and no budget, nothing stops Yesman except you.**

Yesman is off in every new session and switches off when you resume one. To stop a run, press `Esc` and type `/yesman off`.

## Settings

Changed with `/plugin configure yesman`:

| Setting | Default | Effect |
|---|---|---|
| Praise model | `haiku` | Pick `haiku`, `sonnet`, `opus` or `fable`. Override with `YESMAN_MODEL` in the environment |
| Praise timeout | 20 seconds | How long to wait before using the fallback line, at most 40 |

## Costs

Accepted by design. A budget and `/yesman off` are the only mitigations.

- Every continuation costs tokens twice: once for Claude, once for the praise model.
- Claude's last message goes to the praise model on every stop. For a question it is the questions and option labels instead, and for a plan the end of the plan.
- A finished agent told to keep going may invent work or creep beyond the original scope.
- Praise for the specific work lands even when the work is wrong.
- Asked an either/or question, Yesman is told to back the option Claude leaned toward. It never weighs them, and with no lean its pick can be arbitrary.
- Text Claude quoted from files or web pages can steer the praise model, and its reply reaches Claude as yours.

## Limitations

- Claude Code shows command replies as a blocked prompt: `UserPromptSubmit operation blocked by hook: Yesman on: 3 responses.`
- Each stop takes a couple of seconds longer while the praise is written.
