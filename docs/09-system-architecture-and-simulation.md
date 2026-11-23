# Fabric system architecture and continuous simulation

Design proposal for discussion, 2026-11-13. Fabric has three major systems:
**Identity**, **Templater**, and **Builder**. A shared command interface and event
router connect them to the UI and Factorio. Automated players are external users
of the product, not modules, services or dependencies of Fabric. Smaller modules
remain inside these systems rather than becoming additional high-level concepts.

The architecture preserves Seppi's decisions: a diff never requires manual
identity resolution; unproved continuity becomes removed plus added; ordinary
inventory rebuilding is new; separate saves are independent; native Factorio
behavior remains unchanged. If the original machine stays and another is built,
the additional machine is an addition. Proven movement is an improvement to the
diff, not a prerequisite for producing it.

This proposal supersedes conflicting identity and communication assumptions in
`02-design.md`. It specifies the target architecture and testing program; the
prototype code has not yet been reorganized into these boundaries.

## The three systems

| System | Question it answers | Internal responsibilities | Owns |
|---|---|---|---|
| Identity | What exists, and what changed? | World capture, settings and wire adapters, runtime identity evidence, snapshots, complete diffs | Observations, runtime mappings, continuity evidence |
| Templater | What should this Fabric instance contain? | Immutable template versions, composition, slots and repetition, instances, ownership, overrides and deliberate removals | Design intent and resolved desired generations |
| Builder | How do we reach that state without damaging unrelated state? | Planning, preconditions, bounded execution, operation receipts, confirmation and recovery | Plans, pending operations and execution progress |

The UI displays these systems' read models and submits commands. It owns no
construction logic. The command interface and event router are thin application
infrastructure, not a fourth domain system containing duplicate rules.

## Communication map

Solid arrows carry commands, observations or world operations. The dotted arrow
carries execution receipts that explain which observed effects Builder requested.

```mermaid
flowchart TD
    U["Fabric UI"] -->|Fabric commands and queries| G["Shared command interface and event router"]
    G -->|User intent commands| T["Templater"]
    G -->|Capture and comparison requests| I["Identity"]
    W["Factorio world"] -->|Engine events| G
    G -->|Ordered engine observations| I
    I -->|Snapshots and complete diffs| T
    I -->|Observed world revisions| B["Builder"]
    T -->|Desired generation and ownership rules| B
    B -->|Build, configure, wire, deconstruct| W
    B -.->|Exact operation receipts| I
    U -->|Ordinary Factorio gameplay| W
    classDef domain fill:#e8eefc,stroke:#4969a8,stroke-width:2px
    class I,T,B domain
```

Queries return through the shared interface. The UI can request
Identity's change preview, Templater's templates and instances, and Builder's job
status. These return paths are omitted from the diagram to keep it readable.

All cross-system communication uses explicit, versioned data contracts. A system
may query another system's published snapshot, but may not mutate its tables or
keep a mutable pointer into its state. Each system writes only its own storage.
Save/load orchestration checkpoints all three together.

| Sender | Receiver | Contract and purpose |
|---|---|---|
| UI | Command interface | `Command`: request ID, actor, scope, action, arguments and relevant expected revision |
| Command interface | Templater | Validated intent such as publish, place instance, change placement, remove instance or set an override |
| Command interface | Identity | Capture or compare a defined scope; a Commit workflow can request this through the application layer |
| Event router | Identity | Engine observations in a defined order, including exact runtime objects and event tick |
| Identity | Templater | `WorldObservation` and `Diff`: observed state and complete added, removed, moved and changed records |
| Templater | Builder | `DesiredGeneration`: desired pieces/settings/wires, pinned dependency versions, claims and deliberate removals |
| Identity | Builder | Current observed state and its revision, including exact runtime incarnations and outstanding ghosts |
| Builder | Identity | `OperationReceipt`: exact operation, target, generation, expected effect and evidence of confirmation |
| Builder | Command interface | `BuildStatus`: queued, running, awaiting construction/resources, needs replanning, or settled |
| All three | Command interface | Read-only views for the UI, automated players and tests |

Requests are acknowledged separately from completion. For example, `PlaceInstance`
can return a job ID immediately; the UI and tests later observe that job's status.
A repeated delivery of the same request ID must not place another instance.
Two genuinely separate placement commands must remain separate actions.

The router orders events and dispatches them. Domain decisions remain in their
own systems. Avoid an unrestricted event bus where any subscriber silently writes
any other system's state.

## Communication rules that prevent feedback bugs

Templater alone decides instance membership, precedence, overrides and desired
state. Builder does not infer ownership from whichever machine happens to be
closest. Identity establishes continuity evidence, not instance ownership.

Builder is the only path for **Fabric-managed** world mutations. Ordinary player
building, mining and other native actions still happen normally and enter through
observation. Capture-related engine work, such as temporary blueprint extraction,
is isolated in adapters and must not alter the player's world.

A Builder receipt identifies a particular operation and expected effect. Identity
matches actual events against it. Builder records the requested effect before
calling the engine, so even nested callbacks can be attributed; observed confirmation
is recorded afterward. Identity never uses a global switch such as “ignore all
events this tick.” Templater records genuine player changes without mistaking
Fabric's own work for a new override.

Each scoped desired or observed revision changes only when its meaningful state
changes. Relevant changes schedule reconciliation. Confirmation of an already
requested operation updates progress; it must not publish another template
version or enqueue the same build forever.

Plans carry their desired generation, observed revision and exact preconditions.
Builder revalidates immediately before effects. A newer publication or intervening
player edit causes replanning of remaining work. It does not trigger a destructive
rollback of everything that has already happened.

Internal template piece IDs, instance piece paths and runtime entity references
are distinct. A repeated component receives its own instance path. A runtime unit
number is not a permanent template identity. IDs are interpreted inside their
save context; this architecture defines no identity or merging between saves.

## Two example flows

### Publishing a template change

1. The UI or agent sends `CommitTemplate` through the shared command interface.
2. Identity captures the edit scope and produces a complete diff against the
   relevant baseline. Unproved rebuilding is removed plus added.
3. Templater creates an immutable version, resolves affected instances with their
   local overrides, and publishes a new desired generation for each affected scope.
4. Builder compares desired state with Identity's observed state, existing claims
   and in-flight operations. It plans only necessary changes.
5. Builder executes bounded operations and supplies exact receipts. Factorio
   produces real events, and Identity observes the resulting world.
6. Builder confirms completion against actual observations. The UI reads progress;
   closing it does not stop the job.

A job pins a complete component-version manifest. “Follow newest” schedules newer
generations; it does not mix different dependency versions halfway through one job.

### Cancelling a cut source

1. A player cuts a machine and pastes its destination ghost.
2. Another player cancels deconstruction of the source. Native Factorio leaves the
   source standing and may still build the destination.
3. Identity observes two objects. The old machine retains its identity; the other
   is new unless a valid independent continuation proves otherwise.
4. Comparing the final world against the original baseline gives an addition.
   Templater records the resulting design change in the relevant edit context.

Fabric neither cancels native construction to enforce its old prediction nor asks
someone to resolve an identity question.

## A complete diff is not a demolition plan

Identity's removed/added classification does not by itself authorize destruction.
Builder considers actual existing objects, explicit desired changes, ownership and
operation preconditions. An unchanged chest must keep its runtime object and
inventory even if some unrelated template piece changes.

Likewise, uncertainty about continuity is different from inability to read a mod's
settings. Removed plus added cannot recover an unreadable Cybersyn field. Identity's
capture adapters declare their field coverage; required codec failures are engineering
defects, not manual identity-resolution workflows. Builder must not reconstruct an
object using an incomplete payload and thereby erase unobserved settings.

Builder distinguishes three states: **desired**, **requested**, and **observed**.
A ghost can be correctly requested while its machine does not yet exist. Waiting
for materials or an obstructed build is construction progress, not an unknown diff.
Completion requires observed postconditions, not merely an empty command queue.

## Continuous simulation laboratory

Seppi's requested long-term testing system runs sustained actual gameplay trials.
Player agents use Fabric to accomplish gameplay goals; observers watch for failures
that players miss; fixers repair reproduced defects. This is a completely separate external simulation laboratory, not part of Fabric
and not part of its ordinary test runner. Fabric must build, run and pass its
regression suite without this laboratory installed or running. The laboratory
depends on a frozen Fabric release and its public interfaces; Fabric never depends
on laboratory code, agent providers, observers or fixers. It has a separate entry
point, configuration, process lifetime and artifacts. Reproduced failures are
exported into the ordinary regression suite as deterministic tests without an
agent dependency.

```mermaid
flowchart TD
    C["Frozen candidate build, initial save and workload"] --> P["Player agents play Factorio with Fabric"]
    P --> F["Real Factorio plus Fabric"]
    F --> O["Read-only observers and invariant checks"]
    P --> R["Player issue reports"]
    O --> Q["Evidence and issue triage"]
    R --> Q
    Q --> M["Replay and minimize the failure"]
    M --> T["Permanent failing regression"]
    T --> X["Fixer works in an isolated branch"]
    X --> V["Regression, integration and E2E gates"]
    V -->|All required gates pass| C
    V -->|Failure| X
```

### Players

Player agents receive the ordinary user guide, goals, public read models and the
same available actions as users. They do not receive source code, private storage,
internal correctness flags or the observer's privileged diagnosis. Their knowledge
is sufficient to use the mod, not tailored to avoid its implementation weaknesses.

Fabric actions go through the same command interface as UI clicks. Ordinary
Factorio actions use an explicit player-action adapter with normal actor and reach
semantics where applicable. It must not directly write Fabric's private state.
Scenario setup may provide infinite materials, a powered sandbox and robots;
players still have to carry out the actual building and editing workflows.

Use both goal-directed play and deliberately varied behavior. Example campaigns:

- Build gear production, save it as a template, place several instances and expand
  capacity while keeping existing production running.
- Build and modify a station design using supported mod settings, then update
  instances without breaking a local configuration.
- Collaborate on adjacent factories while one player edits templates and another
  changes an existing instance.
- Experiment with components, slots and repeated designs, including changing one's
  mind, undoing actions and reloading midway through work.

Include realistic survival/resource constraints in some cohorts and infinite-item
sandbox play in others. Scripted targeted scenarios cover precise known hazards;
exploratory agents discover action combinations the test author did not anticipate.
Players may report confusing behavior, unexpected results or inability to achieve
a goal even when no invariant has failed.

### Observers

Observers have read-only access to gameplay state and additional test telemetry:
command histories, revisions, receipts, ownership, queue progress and engine logs.
They may inspect deeper information than players but cannot repair the running
world or steer players around a defect.

Combine deterministic checks with agent analysis. Code checks catch violations
such as inventory loss, duplicate ownership, mutation of immutable versions,
unrelated destruction, repeated idle rebuilds, stuck jobs and inconsistent state
following reload. Agent observers examine unexpected workflows, confusing feedback
and failures to achieve a stated gameplay goal.

Observer output is an issue hypothesis with evidence, not automatic proof. Triage
deduplicates reports, distinguishes invalid player actions from bugs, and assigns
severity. Validate the observers themselves against disposable known-failure
fixtures so a quiet observer cannot be mistaken for a reliable system.

### Fixers and regression capture

Fixers receive the failure bundle and may inspect source. They work in isolated
branches or worktrees. They do not hotpatch the build under an active campaign.
Every run stays tied to its initial source hashes, engine/dependency versions,
initial save and scenario settings.

The repair loop is:

1. Preserve the failing run and identify the last good checkpoint.
2. Replay its actual action log and verify the failure against a stated invariant.
3. Reduce the sequence where possible and add a permanent regression. Demonstrate
   that it fails on the faulty version.
4. Fix the responsible code. An independent verifier checks that the test's expected
   behavior was not weakened simply to make the patch pass.
5. Run the regression, relevant module tests, engine adapters, full Fabric workflows,
   persistence checks and the supported dependency profiles.
6. Admit the new frozen build into a fresh simulation cohort and replay the original
   failure against it. Preserve a stable reference cohort for comparison.

Only validated changes enter the next candidate. A suspected rare issue that cannot
be replayed stays recorded with its evidence; it is not quietly counted as fixed.

### Reproduction across hours of play

A seed alone does not reproduce an agent's decisions. Record the actual ordered
commands, actor, arguments, game ticks and outcomes. Replay that log without asking
an LLM to make the same choices again. Save periodic engine checkpoints and record
scheduled external inputs such as publications, reloads and dependency changes.

Failure bundles include source and test hashes, engine/mod versions, initial save,
action log, seed, observations around the failure, diagnostics and a useful failure
save. Replay in the same initial environment first. Minimization must retain
meaningful timing and interleavings rather than compressing every action into one tick.

A supervisor controls process lifetime, resource budgets and checkpoints. Campaigns
can run for hours without needing a single chat turn to remain alive. It restarts
failed workers with retained evidence, limits concurrent fixer work, and keeps the
immutable candidate and test environment distinct from a developer's working tree.

### Measuring when bugs become rare

Measure unique confirmed defects by severity, build, dependency profile and behavior
class. Record exposure as well: completed gameplay goals, commands, publications,
construction completions, reloads, overlap cases and concurrent edits. An idle world
with no errors is not a successful campaign.

Set release thresholds after initial baseline measurements. A candidate should have
all required deterministic regressions passing, no unresolved critical failures,
completed coverage obligations, and a sustained low rate of newly confirmed defects
across varied fresh campaigns. Use workloads and seeds not supplied to fixers to
reduce overfitting. Report uncertainty and workload coverage with the rate.

The laboratory continues after release. “Bugs are infrequent” is a measured property
of a particular candidate and workload, not proof that no future bugs can occur.

## Headless testing and native coverage

Local background operation must explicitly select a headless backend, use disposable
profiles, limit concurrent engine work, and never fall back to a graphical client
or OS input automation. Failures preserve artifacts; cleanup stops only owned
processes. Existing `identity/tests/multiplayer.py` launches graphical clients and
must not be used unchanged in this mode.

Headless campaigns can exercise real Fabric commands, real engine actions, robots,
save/reload and functional GUI handlers. They must advance actual game ticks and
wait for postconditions with tick limits. They must not declare success after
synchronously draining the application job queue.

Tests of physical pointer interaction, held controls and true client synchronization
remain separately labelled. Run those on dedicated client-capable test infrastructure.
Several scripted player actors on one server are useful concurrency tests, but they
do not establish multiplayer-client synchronization or native input correctness.

## Live edits while robots work

A Fabric command applies a desired blueprint plan and hands the native build and
deconstruction orders to Factorio. The editor can accept another command while
construction is incomplete. The saved model tracks accepted desired pieces,
exact Fabric-owned ghosts and deconstruction marks, and individually confirmed
runtime entities. An updated plan supersedes earlier intent in that same scope.
It can keep an unchanged order, cancel an exact obsolete ghost, deconstruct an
obsolete confirmed entity, or preserve a piece whose Fabric deconstruction
mark can still be canceled. If the native removal already happened, the latest
plan can request a new build. Existing entities and native orders outside
Fabric's claims require their own evidence before modification.

The sandbox offers Instant build once active robot plans have finished. The
editor stays available in robot mode while native work continues. If a ghost
was explicitly canceled, a player can retry its construction after reviewing
the position. Fabric verifies the footprint again before issuing a new order.

The simulation separates the player who edits plans from the player who
provides material. Both use the same Fabric commands and native game actions
available in a normal session. An observer compares accepted intent with
Factorio entities, ghosts, marks, inventory and native robot events.

| Situation | Outcome to check |
| --- | --- |
| Empty stock or network unavailable | Apply releases the editor. No body is created. The outstanding request is visible. |
| Partial delivery | Some exact bodies can settle while other pieces remain ghosts. Both can still be edited. |
| Replace the plan before a robot arrives | Obsolete Fabric ghosts disappear, unchanged ghosts retain their identity, and new intent has one request per piece. |
| Replace the plan after a native build | The obsolete proven body gets native deconstruction. Items return to the network. |
| Re-add a removal still marked | Cancel only Fabric's exact mark. If the robot has already mined the piece, request a replacement according to the newest plan. |
| Foreign occupant or external cancellation | Preserve foreign entities and native orders. Report claims that need intervention. |
| Duplicate requests, stale edits, and two actors | A repeated request does not duplicate work. A stale edit fails before altering desired state. A second actor can edit while physical work continues. |
| Save/restart partway through | Save pending intent, native evidence, and deconstruction ownership. Confirm the latest plan and inventory effects after restart. |
| Rail dependencies or unavailable materials | Account for a missing dependency or obstruction without turning native waiting into an editing job. |

The observer records cases it actually runs. Seed variation within a case
does not stand in for a different transition or a different saved-world schema.

## Implementation sequence

1. Agree the three-system boundaries, data contracts and storage ownership. Preserve
   existing UI behavior while moving its actions behind the shared command interface.
2. Establish a headless runner, deterministic scenario format, observation checks,
   source manifests and failure artifacts. Retain the existing module regressions.
3. Prove one complete workflow: publish a template change to two instances, preserve
   a local override, wires and chest contents, save/reload mid-job, finish real
   construction, and show that another reconciliation performs no world mutations.
4. Integrate the first automated player and deterministic observers through those
   same public interfaces. Add the cancelled-source/additional-destination case.
5. Add multiple player roles, longer campaigns, component/slot/neighbor workloads,
   and goal-based observers. Keep capability coverage explicit.
6. Add replay/minimization and the isolated fixer pipeline. Require independent
   verification before promoting a candidate, then run sustained varied campaigns.

The simulator does not replace regression tests. It continually supplies new
reproductions to them, while the regression suite prevents known failures from
returning in later simulation builds.
