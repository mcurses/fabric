#!/bin/bash
set -euo pipefail
SOURCE=$(cd "$(dirname "$0")" && pwd)
BIN="${FACTORIO_BIN:-$HOME/Library/Application Support/Steam/steamapps/common/Factorio/factorio.app/Contents/MacOS/factorio}"
[[ -x "$BIN" ]] || { echo 'Set FACTORIO_BIN to an executable supporting headless --test-scenario.' >&2; exit 1; }
args=(--factorio "$BIN" --suite "${1:-all}")
if [[ -n "${FABRIC_TEST_SAVE:-}" ]]; then args+=(--save "$FABRIC_TEST_SAVE"); fi
exec python3 "$SOURCE/tests/headless.py" "${args[@]}"
