# Development

`direnv allow` (or `nix develop`) loads the tools: `bash`, `jq`, `node`, `pnpm`, `shellcheck` and `shfmt`.

```sh
claude --plugin-dir .      # try the checkout without installing it
bash tests/run.sh          # hook tests, with a stub model
bash tests/e2e.sh          # a real Claude Code session; spends a few Haiku calls
nix fmt                    # shfmt, shellcheck, nixpkgs-fmt, prettier for *.md
claude plugin validate .
```

## Layout

| Path               | What it is                                                                                |
| ------------------ | ----------------------------------------------------------------------------------------- |
| `hooks/`           | The hooks and their shared `lib.sh`. The comments there explain the design                |
| `skills/yesman/`   | The `/yesman` entry for autocomplete; the command itself is handled by `hooks/command.sh` |
| `tests/`           | `run.sh` (stubbed) and `e2e.sh` (real session)                                            |
| `assets/src/`      | Sources for the logo, the site and the link-preview card                                  |
| `assets/`, `site/` | Generated. Don't edit by hand. `site/index.html` and `site/favicon.svg` aren't committed  |

## Logo, site and card

```sh
node assets/src/build.js          # logo SVGs, plus site/index.html and favicon to preview locally
pnpm install && pnpm card         # site/og.png, the link-preview card
bash assets/src/render.sh         # all of the above plus the PNG icon (needs inkscape)
bash assets/src/render.sh --text  # also re-outlines the wordmark, after editing words.svg
```

The card is laid out in `assets/src/card.mjs` and drawn with [takumi](https://takumi.kane.tw). The site is published at https://yesman.drake.dev/, set as `SITE_URL` in `build.js`.
