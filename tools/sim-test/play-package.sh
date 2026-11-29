#!/usr/bin/env bash
# Builds a playable test package: the original package with Fabric replaced by a changed source copy.
#   ./play-package.sh ORIGINAL.zip MOD_SOURCE_DIR TARGET_DIR
# The original zip and its extracted folder are not touched. TARGET_DIR must not exist yet.
set -euo pipefail
original=$1; source=$2; target=$3
[[ -f "$original" && -d "$source" ]] || { echo "usage: $0 ORIGINAL.zip MOD_SOURCE_DIR TARGET_DIR" >&2; exit 2; }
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
(cd "${inner[0]}" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | LC_ALL=C sort | xargs shasum -a 256 > SHA256SUMS)
mkdir -p "$(dirname "$target")"
mv "${inner[0]}" "$target"
echo "$target"
