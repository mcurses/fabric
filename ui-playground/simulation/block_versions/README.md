# Block Versions shadow rehearsal

Run the October 24 save through a paused Factorio server in a new scratch directory.

```sh
factorio_support="$HOME/Library/Application Support"
factorio_app="$factorio_support/Steam/steamapps/common/Factorio/factorio.app/Contents/MacOS/factorio"
python3 -B simulation/block_versions/rehearse.py \
  --factorio "$factorio_app" \
  --save "$factorio_support/factorio/saves/_qultion4.zip" \
  --mods "$factorio_support/factorio/mods" \
  --output "/tmp/fabric-block-versions-rehearsal"
```

The runner pins the original save, leaves a byte-identical copy beside the evidence,
and checks both after the run. It verifies the loaded working copy before normal
shutdown, which may resave that expendable copy. The private server binds
loopback and runs a copy of Block Versions 0.4.23 that retains the legacy data
stage with its control script replaced by `reader.lua`. The reader has one console
command and no registered migration or reconciler. It captures the loaded world
before and after the export and blueprint decoding, within the same game tick.

- `profile/script-output/legacy.jsonl` contains the full saved module revisions,
  top-level and nested placements, slots, exact game library book, dev records
  and a type-preserving representation of additional readable legacy fields.
  Opaque runtime handles are described at their exact storage path. Two
  recalculable legacy caches are listed as excluded.
- `before-world.jsonl` and `after-world.jsonl` contain the census of player-force
  entities on each surface with a saved Block Versions cell. Total entity counts
  cover each of those surfaces. Per-entity observations include inventory
  quantities and quality, observed wires, fluid contents, belt contents and
  demolition marks.
- `before-cooperative.jsonl` and `after-cooperative.jsonl` contain real cooperative
  captures for each saved cell. They include blueprint settings, wires, and
  mod-provided graph tags. `shadow-decode.jsonl` records Factorio's independent
  decoding of each saved blueprint revision.
- `fabric-shadow.json` contains inert Fabric-centered template revisions, cell
  placement records, and the observed geometry matches. Legacy slots are
  cell-wide, so they retain their donor offset and need an explicit Fabric host
  before any slot conversion. Shared claims, missing occupants, and separate
  instance settings are reported as observations. No match grants ownership.
- `audit.json` verifies the two world captures, cooperative captures, and all
  save hashes. Factorio 2.1.24 loads this archived 2.1.23 map first. The measured
  before/after interval starts after that engine load.

The output exercises the read-only migration path. Fabric currently has no
production importer for this shadow, so no Fabric workspace is attached and no
cutover runs.
