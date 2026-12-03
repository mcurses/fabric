# sim-test: a simulated player for a Fabric test package, without a game window

`sim.py` runs a throwaway copy of a Fabric test package on a local headless Factorio server and operates Fabric's
GUI the way a player would: it reads what is on screen and clicks, ticks, picks, types, hovers and drags. Clicks go
through Fabric's own hidden test interface, so the mod's real event handlers run. Nothing opens on screen.

    ./sim.py reset            # fresh copy under ~/fabric-sim/main, server started
    ./sim.py view             # the player's screen as text; every control has a number
    ./sim.py click 47332      # then: check, select, text, hover, drag, mine, wait, state, log
    ./sim.py stop
    ./sim.py --run fz fuzz --seed 2 --episodes 8 --steps 60

Options before the command:

- `--package WHAT`: what the run is a copy of. `newest` (the default) is the save the player wrote last, an autosave
  too, in any package under `~/code/fabric-testpacks/`, with that package's mods: the tests run in the state Max plays
  in, with the templates he built. `fresh` is the start package `fabric-0.3.11-max-test.zip`. A package folder means its
  newest save; a save file or a package zip is taken as it is. `reset` prints which save it copied and from when.
  Neither the save nor the package is changed.
- `--run NAME`: the run directory `~/fabric-sim/NAME` (default `main`).
- `--slot N`: port offset, so several runs can be up at the same time (each run needs its own slot).
- `--mod-source DIR`: use a changed copy of Fabric's source in place of the mod packed in the test package.
  `patched/fabric-ui-playground_0.3.11/` is such a copy: 0.3.11 plus fixes; `git log -- tools/sim-test/patched` lists them, and the first commit there is the unchanged source.
- `--player N`: act as the save's player N (default 1).
- `fuzz --keep`: leave the last episode's server running, to look at where it ended.
- `lua CODE` (a command, for debugging): runs CODE in Fabric's own Lua state; `rcon.print(...)` is the answer.

## What must not change (checked after every gesture)

Every gesture made with `click`, `check`, `select`, `text`, `hover`, `drag`, `mine` and every gesture of `fuzz` is
checked against Fabric's own data before and after (the `ORACLE` in `sim.py`). A breach is printed as `BROKEN (...)`
and is a finding in `fuzz`:

| Check | Meaning |
|---|---|
| own objects changed | a template's own objects (what Stitch would store) changed, by a gesture that edits nothing: anything but Discard, Stitch into, accepting or discarding a change, or the player's own building |
| opened template differs from what is stored | a template just rendered in the Library shows other objects than its stored version and says it has no unstitched edit |
| World changed by a display-only gesture | a toggle, tab, picker, preview, Go there or Cancel changed the objects in an instance square (checked only in Instant build with no work queued) |
| pending count disagrees | the editor's "N pending changes" says 0 while the template has unstitched edits, or the other way round |

## Do/undo and two-way checks (`checks`)

    ./sim.py --run ck --mod-source patched/fabric-ui-playground_0.3.11 checks ["Bay spine" [Refuel]]

On a fresh copy of the save, opens the template (default Bay spine) in the Library and checks:

- Do/undo: every eye, build and part-of switch clicked twice; adding a reference (default Refuel) at its fixed position
  and removing it; adding it placed freely (turned, as a shift-build) and removing it; choosing an overlapping piece and
  choosing back; an edit and Discard. Each must leave the template's own objects, its references, whether it has
  unstitched edits, and the World as they were.
- Two ways: the preview of a reference against where it lands; what the cursor pasted against what is stored; Stitch
  without an edit against no change; every instance in the World against what its templates hold (what is missing must
  be listed as a change or "No room").

The results go to `~/fabric-sim/<run>-checks/checks.md`. `--keep` leaves the server running.

## Random gestures (`fuzz`)

Every episode starts from a fresh copy and makes random valid gestures on whatever Fabric shows, with now and then
an entity removed by hand. After every gesture these are checked:

| Check | Meaning |
|---|---|
| work queue jammed | Fabric holds a failed step and takes no further work |
| step failed, released with its button | a step failed, and a button on its panel (Dismiss, Retry, Leave it there) freed the queue |
| control answers with an error | an enabled control led to an error in the log |
| control does nothing | an enabled control changed nothing visible and said nothing |
| work never finishes | the queue is still busy 2400 ticks later, not waiting for robots |
| game crashed | the server process died |
| untouched save lists patches | patches exist before any gesture (only for `--package fresh`: a player's save may hold changes on purpose) |
| Instant build cannot be switched on | checked at the end of an episode |

Findings go to `~/fabric-sim/<run>-fuzz-<seed>/findings.md` with the gestures that led there, and every gesture to
`trace.jsonl`. A control that ended an episode is avoided in later episodes so they get further.

## How the copy differs from the package

1. `driver/` is added as the mod `fabric-ui-test-driver`. Its name switches on Fabric's test profile (every player
   takes part, some automatic saves are skipped).
2. In Fabric's `control.lua`, `game.connected_players` becomes `game.players`: the save's player is never online on
   a headless server, and the per-tick work would skip them.
3. `player.print(...)` also writes to the log, so the tool can read what the player was told.
4. At start the player is put into the god controller. The engine crashes when a mod moves a logged-out player who
   still owns a character into the editor.
5. Fabric's `control.lua` ends with `__SIM_R=R`, so the checks above can read its runtime module from a console command.

## Limits

- No pixels: overlapping windows, colours and map rendering are invisible to it. Window positions are reported.
- Map gestures are limited to removing an entity; no free placing, no blueprint cursor.
- One player. The server listens on 127.0.0.1 only (game 34430, RCON 27430, plus the slot number).

## Looking at it on screen

The server of a run accepts a real game window as well. Start the run on its own slot, then start Factorio with
`--mp-connect 127.0.0.1:<34430 + slot>` and `--mod-directory ~/fabric-sim/<run>/mods`; the window joins as the save's
player, and `sim.py` gestures show up in it. `sim.py lua "game.take_screenshot{player=game.players[1],show_gui=true,
path='vis/x.png'}"` writes what that window shows to its `script-output/vis/`.

## A playable package from a changed copy

`./play-package.sh ORIGINAL.zip MOD_SOURCE_DIR TARGET_DIR` unpacks a test package into TARGET_DIR (which must not
exist), swaps in the changed Fabric source as the mod zip and rewrites the checksums. The original is not touched.
Start it like the original: `bash TARGET_DIR/play.command`.

A fourth argument takes the player's work along: the folder of the package played last (its newest save, an
autosave too if that is the newest) or a save file. The script prints which save it took and from when. The new package then starts from that save, so templates changed while testing are
kept from package to package; the original start save stays beside it as `*-original.zip`.

`sim.py` tests against that state by default (`--package newest`).
