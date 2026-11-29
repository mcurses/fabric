#!/usr/bin/env bash
# Builds a playable test package: the original package with Fabric replaced by a changed source copy.
#   ./play-package.sh ORIGINAL.zip MOD_SOURCE_DIR TARGET_DIR [CARRY]
# The original zip and its extracted folder are not touched. TARGET_DIR must not exist yet.
# CARRY takes the player's work along: a save file, or the folder of the package played last (its newest save is
# taken, an autosave too if that is the newest). That save becomes the one play.command loads; the package's own start save stays
# beside it as *-original.zip. A copy is taken; the package it comes from is not touched.
set -euo pipefail
original=$1; source=$2; target=$3; carry=${4:-}
[[ -f "$original" && -d "$source" ]] || { echo "usage: $0 ORIGINAL.zip MOD_SOURCE_DIR TARGET_DIR [CARRY]" >&2; exit 2; }
if [[ -d "$carry" ]]; then
  carry=$(ls -t "$carry"/saves/*.zip | grep -v -- '-original\.zip$' | head -1)
fi
[[ -z "$carry" || -f "$carry" ]] || { echo "no save to carry at $carry" >&2; exit 1; }
[[ ! -e "$target" ]] || { echo "$target exists already; remove it or pick another name" >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unzip -q "$original" -d "$work/package"
inner=("$work"/package/*/)
mod=$(basename "$source")
rm "${inner[0]}mods/$mod.zip"
mkdir "$work/mod"
cp -R "$source" "$work/mod/$mod"
(cd "$work/mod" && zip -q -r -X "${inner[0]}mods/$mod.zip" "$mod" -x '*.DS_Store')
if [[ -n "$carry" ]]; then
  start=$(sed -n 's|^save="\$profile/saves/\(.*\)"$|\1|p' "${inner[0]}play.command")
  [[ -n "$start" && -f "${inner[0]}saves/$start" ]] || { echo "cannot tell which save play.command loads" >&2; exit 1; }
  mv "${inner[0]}saves/$start" "${inner[0]}saves/${start%.zip}-original.zip"
  cp -p "$carry" "${inner[0]}saves/$start"
  echo "carried: $carry ($(date -r "$carry" '+%Y-%m-%d %H:%M'))"
fi
(cd "${inner[0]}" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | LC_ALL=C sort | xargs shasum -a 256 > SHA256SUMS)
mkdir -p "$(dirname "$target")"
mv "${inner[0]}" "$target"
echo "$target"
