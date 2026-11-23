# Fabric integration builds

Fabric uses one Factorio mod for the editor, template publication, exact
runtime entity observations, and queued instance updates. It retains the
internal mod name `fabric-ui-playground` for existing Fabric demo saves.
Run first in a new save or a disposable copy of a Fabric save.

`python3 ui-playground/package.py OUTPUT_DIRECTORY` packages the current
mod source. Install the resulting zip in the Factorio mods directory with
Factorio 2.1.24 or later, Space Age, Cybersyn, Cybersyn 2, and
Ghost Scanner Ignore Assigned. The demo uses a fixture library and dedicated
Fabric surfaces. Use `/fabric demo` as an administrator in a dedicated save
to initialize that environment. Demo initialization unlocks research and
gives the invoking player editor permissions. Sandbox placements use
Factorio's construction robots by default. The **Instant build** checkbox
in the Fabric sidebar changes the mode for the next build job. Open an
initialized workspace with `/fabric`.

Use `/fabric attach [size]` as an administrator to connect the default player
force to its current gameplay surface. The default grid is 64 tiles. Fabric
starts with an empty grid template and a separate drafting surface. Construction
consumes items from the game's logistic network and deconstruction returns
items through the native robot workflow. Fabric applies the blueprint plan
and frees the editor. Outstanding orders continue with Factorio and survive
save/restart. Robot placement currently supports entity ghosts.
Authored floor tiles and linked Things entries are pending support.

## Verification

`./ui-playground/smoke.sh` runs the Lua regressions and engine suites in
fresh headless profiles. Those profiles use the same queue as the game UI.
Set `FACTORIO_BIN` to choose the executable and `FABRIC_SOURCE_MODS` to
choose where to find the required mod archives. The builder suite exercises
a publication applied to two instances with a process or Lua reload
checkpoint, local settings, inventory and wires.

## Simulation interface

An external scenario may call `remote.call('fabric-v1', method, ...)` on
an isolated headless Factorio server. Run the server from the supplied
test harness or an equivalent disposable profile. The scenario and its
drivers stay outside the mod.

- `catalog()` returns template IDs, published version numbers, instance
  IDs and template references.
- `template_versions(template_id)` returns the versions available for
  checkout. Checkout changes the draft. Commit publishes it as a new version.
- `submit(player_index, request_id, command)` submits a command for an
  initialized Fabric player. Resubmitting that player's request ID returns
  the original outcome. When the queue is busy, use the same request ID
  on retry.
- `status(player_index, request_id)` reports queued, running, settled,
  failed, interrupted or unknown for the Fabric command. Settlement means
  Fabric applied the plan. Running Fabric commands include their step index
  and task count. Failures include an error string.
- `construction_status(limit, cell_id, offset)` reports native work independently
  of the command queue. A page contains at most 100 exact request rows with
  surface, entity prototype, position, quality and state. Optional cell scope
  lets an observer focus on one instance.
- `retry_construction(player_index, cell_id)` requeues missing construction
  ghosts from the accepted plan after the operator resolves a conflict. With
  the cell omitted it checks all scopes, including extensions outside cells.
  It returns the number of ghosts requeued once the edit queue is idle.

Template commands accept `template_id` and an optional
`expected_version`. Actions include `edit_commit`, `edit_discard`,
`edit_checkout` with `version`, `edit_bind_blueprint` with
`blueprint_label`, and `edit_refresh_blueprint`. `create_instance` accepts
an explicit `position = {x = ..., y = ...}`. `place_template` also
accepts `cell_id`, `template_id`, and optional rotation and mirroring.
`update_placement` addresses an existing reference with `cell_id` and
`ref_id`. Supply the changed transform fields and optionally an
`expected` transform to reject stale edits. `unlink_reference` detaches
an exclusively owned placement within its instance using the same IDs.
`rebuild_instance` submits a world reconciliation. Use
`retry(player_index, request_id)` after clearing an engine obstruction to
rerun the saved build step.

Wait for the command to settle before issuing a dependent edit. In robot
mode, the next edit can start with native work outstanding. Use the native
world and `construction_status` to assert physical postconditions at the
intended checkpoints, including while resources are missing or a later
edit changes the plan. Record the seed, submitted commands, source digest,
and first failing checkpoint. A long-running
simulation can use those records to reproduce a failure without its
original agent. See [Architecture and simulation](09-system-architecture-and-simulation.md)
for the planned player, observer, and scenario coverage.
