#!/bin/bash
set -euo pipefail

tests="$(cd "$(dirname "$0")" && pwd)"
source_dir="$(dirname "$tests")"
factorio="${FACTORIO_BIN:-$HOME/Library/Application Support/Steam/steamapps/common/Factorio/factorio.app/Contents/MacOS/factorio}"
profile="$(mktemp -d "${TMPDIR:-/tmp}/fabric-passive-install-XXXXXX")"
printf 'Passive install artifacts: %s\n' "$profile"

mkdir -p "$profile/mods" "$profile/scenarios/passive-install"
if [[ -n "${FABRIC_TEST_PACKAGE:-}" ]]; then
  cp "$FABRIC_TEST_PACKAGE" "$profile/mods/"
else
  mkdir "$profile/mods/fabric-ui-playground"
  cp -R "$source_dir/mod/." "$profile/mods/fabric-ui-playground/"
fi
cp "$tests/passive-install/control.lua" "$profile/scenarios/passive-install/"
python3 "$source_dir/prepare-mods.py" "$profile"
printf '[path]\nread-data=__PATH__system-read-data__\nwrite-data=%s\n' "$profile" > "$profile/config.ini"
"$factorio" --config "$profile/config.ini" --mod-directory "$profile/mods" \
  --test-scenario passive-install --test-ticks 60 > "$profile/run.log" 2>&1
grep -F 'FABRIC_PASSIVE_INSTALL_PASS' "$profile/run.log"
grep -F 'Test passed at tick ' "$profile/run.log"
