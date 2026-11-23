# Fabric regression gates

These tests are the product regression gates. The [external simulation pilot](../simulation/README.md)
uses the Builder scenario as a seeded workload in its own disposable profiles.

Run module regressions:

```sh
lua ui-playground/tests/unit/jobs.lua ui-playground/mod
```

Run the headless engine gates:

```sh
./ui-playground/smoke.sh
```

Set `FACTORIO_BIN` if the executable is not at the default Steam location. The
runner checks that this engine advertises a headless `--test-scenario` mode. There
is no graphical-client fallback. Each invocation freezes the mod/scenario files in
a new disposable profile, copies dependencies, records hashes and engine version,
and retains logs plus `results.json`. It does not edit the normal game profile.
Only one engine process runs at a time; each has a wall-clock timeout.

A successful process exit alone is insufficient. Each suite must emit its expected
pass marker **and** Factorio's test-completion message. Reaching the tick limit is
a failure, even if Factorio exits with code zero. A shorter diagnostic run can use
`tests/headless.py --factorio PATH --suite queue --ticks 1` to verify that timeout
is rejected. This command is expected to fail.

| Suite | Coverage |
|---|---|
| `queue` | Actual engine ticks; saved command execution after the source button is destroyed; submission without a button; failed commands retained across reload |
| `smoke` | Existing functional snapshot, layout, native placement and settings checks |
| `integration` | Existing UI workflows plus destruction of the commit button while work is queued |
| `commands` | Explicit commit/discard targets with another template selected and the editor closed; real ticks, Lua reload, stale-input rejection |
| `builder` | Two instances receive a publication through `fabric-v1`, with an engine Lua reload between instance updates. The test checks local settings, exact retained entity units, chest contents, old and new circuit wires, request idempotency, and a no-op repeat reconciliation. A further publication preserves an unrelated loaded chest while obstructed and resumes the same request once the actor clears it. |
| `placement` | Public placement and update commands translate and rotate an existing reference onto an uncharted target. Builder charts the target, preserves unrelated units and chest inventories, and removes the old copy. |
| `robot` | Two independently stocked sites. Publish and edit while stock and robots are unavailable, retain unchanged exact ghosts across edits and restart, retry one explicitly canceled ghost, supersede a native demolition while the robot is en route, preserve a foreign deconstruction mark, and verify item return. |
| `attach` | Attaches Fabric to an existing game surface and checks that the player, terrain, and unrelated factory assets survive. |
| `persistence` | Optional existing save check; requires `FABRIC_TEST_SAVE` or `--save` |

`smoke.sh` runs the module regressions and eight engine suites by default. It includes persistence when
`FABRIC_TEST_SAVE` is supplied. Select an individual suite with, for example,
`smoke.sh commands`.

For an on-disk Builder restart check, run `tests/headless.py --factorio PATH --suite builder --restart-fixture FIXTURE.zip`.
Use a disposable Factorio save containing player 1. The runner copies it into a private loopback server profile,
saves after one instance has updated, then starts a second headless server from that checkpoint.
It retains the checkpoint, both server logs, and input hashes in the artifact directory.
For the robot workload, use `--suite robot --ticks 6000` with the same optional restart fixture. Its checkpoint saves settled Fabric edits with native orders still waiting for stock. Both scenarios emit setup, command IDs, checkpoints, and observations as JSON Lines in the profile's `script-output` directory.

The queue owns a copy of the command's tags and arguments. GUI references remain
optional presentation handles; they are no longer the source of command arguments
at execution time. Old queued saves migrate while their original element is still
readable. An old job whose arguments are already lost fails visibly rather than
silently reporting completion. Failed command dispatch is retained across reload;
it cannot become a successful empty job simply because an error flag was cleared.

## Current limits

Older GUI scenarios use the disposable `submit_command` adapter and synchronous
`drain` helpers for setup. The Builder, placement and robot scenarios submit
commands through `fabric-v1` and advance through real engine ticks. Some GUI
workflows still depend on form inputs and session selection.

The optional server restart tests load a disk checkpoint in a second headless
process. Client interaction and multiplayer synchronization require their own
coverage.

For every reproduced defect, preserve the failing sequence, add a test that fails
on the broken implementation, then fix it. New tests should assert meaningful
world results or contract failures, not only the absence of a crash. External
simulation discoveries enter these gates as deterministic regressions without
requiring an AI agent to reproduce its decisions.

## Explicit template commands

`template_commands.lua` is an internal Templater application module. Both UI
commit/discard buttons and the test adapter prepare commands through it. A queued
command carries `action`, `template_id`, and `expected_version`; execution resolves
that template directly, without reading the selected template, open editor, or
review panel. Existing button/save `id` fields remain accepted for compatibility.

The expected version guards the published template version. Commit captures the
target draft when execution begins, and discard restores its published content.
The queue validates the target on submission and again at execution. The retry
gate exercises a retained job failure after the player clears an obstruction.

The command integration suite deliberately selects another template and closes the
editor before committing/discarding the named target. The unit suite also checks
version changes between submission and execution and verifies that an invalid
command has no domain effects.

For a regression against an older candidate, `headless.py --mod-source PATH`
uses that mod directory while retaining current scenarios. `--engine-only` can
skip new module tests that the old candidate does not contain; this is explicitly
recorded as skipped in the result and is not the default validation gate.
