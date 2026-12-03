<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/yesman-logo-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/yesman-logo-light.svg">
    <img src="assets/yesman-logo.svg" alt="Yesman" width="480">
  </picture>
</h1>

**Stop being a yesman. Install one instead.** No intelligence. No opinions. Just yes.

A Claude Code plugin that answers Claude's stops with unconditional praise until it has nothing left to ask.

Anthropic reports that [users approve 97% of permission prompts in Claude Code](https://claude.com/blog/auto-mode-default-in-claude-code). Yesman covers the other interruption: Claude stopping to ask whether it should keep going. Automate your most repetitive contribution to software engineering.

## Install

```
/plugin marketplace add bottd/yesman
/plugin install yesman@yesman
```

Needs `bash`, `jq` and the `claude` CLI.

## Use

| Command          | Effect                          |
| ---------------- | ------------------------------- |
| `/yesman`        | Toggle on or off                |
| `/yesman 20`     | On for 20 responses             |
| `/yesman 30m`    | On for 30 minutes               |
| `/yesman off`    | Off                             |
| `/yesman status` | On or off, and responses so far |

## Comparison

| Product           | What it judges                                 |
| ----------------- | ---------------------------------------------- |
| Ralph Loop        | Whether a completion promise appears           |
| cmon              | Whether a completion marker appears            |
| Double Shot Latte | Whether continuing makes sense                 |
| Nonstop           | How to handle obstacles                        |
| `/goal`           | Whether a stated goal is met                   |
| Yesman            | Nothing. Reads Claude's work only to praise it |

## More

[How it works, and what it costs](docs/how-it-works.md) · [Development](docs/development.md) · MIT
