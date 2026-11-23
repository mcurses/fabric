# Fabric: planning docs

Fabric brings the idea of Unity's prefabs to Factorio (the idea, not its vocabulary): a design is authored once, placed
many times, and every placement follows the design when it changes, while keeping what belongs to that one placement. It is the successor of
Block Versions (old repo `mcurses/factorio`, folder `block-versioning/`), whose lessons are the starting point.

The integration worktree combines the playable UI and Identity prototypes. The vocabulary is fixed
(`05-decisions.md` D18): template, instance, placement, component, override, removed piece, edit cell, Commit, Unlink.

| Doc | What it holds |
|---|---|
| `00-brief.md` | What the mod is for, who uses it, the main workflow, principles, scope |
| `01-requirements.md` | What the mod must do: carried over from Block Versions, plus placement, overrides and removal rules |
| `02-design.md` | Design: data model, one reconcile, Commit, overrides, removal, free placement, UI, spikes |
| `03-open-questions.md` | What is still open after round 2 |
| `04-prior-art.md` | Unity prefabs, Block Versions, bplib, 0-things: what we take from each |
| `05-decisions.md` | Decision log per review round, with who decided and what was overturned |
| `06-spike-results.md` | Results of the override, mirroring, event and piece identity spikes (S1, S2, S4, S5) |
| [09-system-architecture-and-simulation.md](09-system-architecture-and-simulation.md) | Identity, Templater, Builder, and the external simulation design |
| [10-integration-testing.md](10-integration-testing.md) | Build, launch, test and drive the integrated mod |
| [11-block-versions-migration.md](11-block-versions-migration.md) | Local shared-save audit and migration rehearsal |

Reading order for a reviewer: 00, 05, 03, then 02; 01 and 04 as reference.

Sources these docs build on (read-only, in the old repo): `LEARNINGS.md`, `AGENTS.md`,
`block-versioning/docs/refactor/01-requirements.md`, `03-fresh-design.md`, `06-adversarial-review.md`,
`07-vnext-plan-v2.md`.
