#!/usr/bin/env bash
# Rebuilds the logo files that build.js cannot make on its own.
#
#   bash assets/src/render.sh          # after changing the head or the colours
#   bash assets/src/render.sh --text   # after changing the text in words.svg
#
# Both run build.js (logo SVGs and the site) and then render the 1024px plugin
# icon, assets/yesman-icon.png, and the link-preview card, site/og.png. That
# needs inkscape and node, and `pnpm install` for the card (see card.mjs).
#
# --text first converts the text in words.svg to outlines, so the logo needs
# no font wherever it is shown, and measures them for build.js: words-out.svg
# and words-out.csv.
#
#   nix shell nixpkgs#inkscape nixpkgs#nodejs -c bash assets/src/render.sh --text
set -euo pipefail

here=$(cd "${BASH_SOURCE[0]%/*}" && pwd)
repo=$(cd "$here/../.." && pwd)

need() {
	local t
	for t in "$@"; do
		command -v "$t" >/dev/null || {
			echo "render.sh: $t not found" >&2
			exit 1
		}
	done
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Keep Inkscape's profile and caches out of the home directory.
export INKSCAPE_PROFILE_DIR="$work/profile" XDG_CACHE_HOME="$work/xdg"

# Uses the Archivo Black kept in fonts/, so the outlines come out the same each
# time. It is from github.com/google/fonts at commit 5026800, under OFL.txt.
outline_text() {
	cat >"$work/fonts.conf" <<EOF
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <dir>$here/fonts</dir>
  <cachedir>$work/cache</cachedir>
  <include ignore_missing="yes">/etc/fonts/fonts.conf</include>
</fontconfig>
EOF
	export FONTCONFIG_FILE="$work/fonts.conf"

	inkscape "$here/words.svg" --export-text-to-path --export-plain-svg -o "$work/words-out.svg" 2>/dev/null
	if grep -q '<text' "$work/words-out.svg"; then
		echo "render.sh: text was not converted to outlines" >&2
		exit 1
	fi
	# One line per word: id,x,y,width,height. build.js lays the lockup out from these.
	inkscape "$work/words-out.svg" --query-all 2>/dev/null |
		grep -E '^(yesman|lgtm|forever),' >"$work/words-out.csv"
	# Inkscape falls back to another font without saying so. At font-size 100
	# Archivo Black sets "yesman" 414.7 wide, so any other width means it was
	# not used.
	if ! awk -F, '$1 == "yesman" && $4 > 410 && $4 < 420 { ok = 1 } END { exit !ok }' "$work/words-out.csv"; then
		echo "render.sh: \"yesman\" came out the wrong width, so Archivo Black was not used" >&2
		exit 1
	fi
	cp "$work/words-out.svg" "$work/words-out.csv" "$here/"
}

need inkscape node
if [[ ! -d "$repo/node_modules/@takumi-rs/core" ]]; then
	echo "render.sh: run \`pnpm install\` first; the card needs takumi" >&2
	exit 1
fi
case "${1-}" in
--text) outline_text ;;
"") ;;
*)
	echo "usage: render.sh [--text]" >&2
	exit 2
	;;
esac

node "$here/build.js"
inkscape "$repo/assets/yesman-icon-light.svg" --export-type=png \
	--export-background='#ffffff' --export-background-opacity=1 \
	--export-width=1024 --export-height=1024 -o "$repo/assets/yesman-icon.png" 2>/dev/null
node "$here/card.mjs" >/dev/null
echo "render.sh: wrote the logo files, the site, assets/yesman-icon.png and site/og.png"
