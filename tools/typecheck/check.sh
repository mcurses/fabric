#!/bin/bash
# Type check of a Fabric source folder against this machine's Factorio API (no game start, about 15 s).
#   tools/typecheck/check.sh [MOD_DIR]      default: the patched 0.3.11 copy
# Needs: brew install lua-language-server; npm install -g factoriomod-debug (fmtk).
# The API definitions are generated once from the installed game into factorio-api/ (not in git);
# delete that folder after a Factorio update. Prints the findings by kind; exit 1 if there are any.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
mod="$(cd "${1:-$here/../sim-test/patched/fabric-ui-playground_0.3.11}" && pwd)"
docs="${FACTORIO_DOCS:-/Applications/factorio.app/Contents/doc-html}"
if [ ! -d "$here/factorio-api/factorio/library" ]; then
  (cd "$here" && fmtk docs -d "$docs/runtime-api.json" -p "$docs/prototype-api.json" factorio-api >/dev/null)
fi
out="$(mktemp -d)"
cat > "$out/luarc.json" <<JSON
{
  "runtime.version": "Lua 5.2",
  "runtime.path": ["?.lua"],
  "runtime.builtin": {"io": "disable", "os": "disable", "coroutine": "disable"},
  "runtime.plugin": "$here/factorio-api/factorio/plugin.lua",
  "workspace.library": ["$here/factorio-api/factorio/library"],
  "workspace.checkThirdParty": false,
  "diagnostics.globals": ["__DebugAdapter", "__Profiler"],
  "diagnostics.disable": ["lowercase-global"]
}
JSON
lua-language-server --check="$mod" --configpath="$out/luarc.json" --logpath="$out" \
  --checklevel="${LEVEL:-Warning}" --check_format=json >/dev/null 2>&1 || true
python3 - "$out/check.json" "$mod" <<'PY'
import json, os, sys, collections
path, mod = sys.argv[1], sys.argv[2]
found = json.load(open(path)) if os.path.exists(path) else {}
lines = []
for file, items in found.items():
    name = file.split(os.path.basename(mod) + '/')[-1]
    for it in items:
        lines.append((it['code'], name, it['range']['start']['line'] + 1, it['message'].split('\n')[0][:160]))
kinds = collections.Counter(l[0] for l in lines)
for kind, n in kinds.most_common():
    print(f'{n:4d}  {kind}')
    if kind != 'need-check-nil' or os.environ.get('ALL'):
        for l in sorted(x for x in lines if x[0] == kind):
            print(f'        {l[1]}:{l[2]}  {l[3]}')
print(f'{len(lines)} findings' + ('' if os.environ.get('ALL') else ' (ALL=1 lists the nil checks too)'))
sys.exit(1 if lines else 0)
PY
