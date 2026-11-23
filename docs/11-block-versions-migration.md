# Block Versions migration rehearsal

The local October 24 copy of Max and Seppi's game is `_qultion4.zip`.
It matches the local Block Versions test save byte for byte. Its SHA-256 is
`8618ed81be08b926041b887eec9cb22bf26bb1587d965ff6c8d9bd6809fc95d3`.
The archived copy contains Block Versions 0.4.23. Use a fresh copy of the
shared game when rehearsing the actual cutover.

A read-only headless inspection found 20 modules, 109 revisions, four frozen
modules, six modules with slots, one with nested uses, and 16 dev-cell records.
Vulcanus has a grid origin at (0, 50), 58 saved blocks, 63 top-level module
claims, 14 slot claims, and four nested references. The mall provider has ten
Cooperative Blueprinting graph edges for its shared inventory. Its contents and
links are part of the migration contract.

## Rehearsal

1. Load an isolated copy with the matching Block Versions version and mod
   dependencies. Inspect the Game blueprint library and export the saved
   template versions, slots, overrides, instance records, and ownership claims
   into a versioned manifest. Identify exact live entities where the legacy
   records provide proof.
2. Import into Fabric in shadow mode. Preserve template versions and the
   existing runtime entities. Report missing records, ambiguous claims, and
   unsupported capabilities before enabling world updates.
3. Compare before and after by surface and instance. Check runtime entities,
   inventory, settings, native wires and Things links, overrides, omitted
   pieces, modules that were frozen, and draft cells. Then exercise edits and a
   save/restart on the same migrated copy.
4. Rehearse the cutover with the latest copied game, then retain a separate
   pre-cutover save so the existing mod and world can be restored together.
   Ensure that only one mod reconciles the world when the new save is used.

Opening an old save or passing the demo's slot tests proves a smaller scope.
The migration gate is the confirmed transfer and a real edit on the migrated
copy without changing unrelated world state.
