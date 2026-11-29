# Fabric: what an agent must know before changing the mod

Fabric brings prefabs to Factorio: a **template** is designed once in the Template Library, placed many times in the
World as **instances**, and every instance follows its template. `docs/` holds the design; this file holds what play
testing taught. **Every fix adds or sharpens a line here**: the rule the bug broke, in one sentence, with whose words
it rests on. A fix without that line is not finished.

The repo and the mod are Max's and Seppi's shared work, not one person's code. The mod under work is the copy in
`tools/sim-test/patched/fabric-ui-playground_0.3.11/` (release 0.3.11 plus fixes; `git log -- tools/sim-test/patched`
lists them).

## How Max works with it

1. In the **World** he looks at an instance, sees what should change, and opens the template behind it (Edit button per
   slot, tabs, the Fabric panel, the Library).
2. In the **Template Library** he edits one template. He is in the map editor there: what he places is built at once,
   there are no robots. Other templates may be shown beside it (a slot preview, a reference) to see how things fit.
3. **Stitch into Template** publishes the edit; the World's instances follow. **Discard Changes** throws it away.
4. Back in the World, each template comes back at the camera position and zoom he left it at.

## Invariants (a change that breaks one of these is a bug, whatever else it fixes)

**The player's work**

- Only the player's own gesture changes a template's own objects. Nothing else does: not adding a reference, not
  removing one, not a preview, not opening, closing or switching. *"Generell sollte eine Reference niemals das
  eigentliche Template verändern … selbst wenn es einen Konflikt gibt, dann sollte der Konflikt angezeigt werden, aber
  niemals mein Template dadurch verändert werden."* (Max, 2026-11-29)
- A conflict is **shown**, never resolved by deleting or replacing. Objects of a reference that do not fit stay
  ghosts; the own objects they collide with are marked red and counted.
- Anything that can lose objects is data loss and outranks every other bug. Before and after every action that
  re-renders a template, its own objects must be the same set unless the player edited them.
- Undoing a step restores the state before it: add a reference then remove it = nothing happened.

**The Template Library**

- The player is in the map editor whenever a template is open, no matter which button opened it. Every new way to
  open a template goes through the same switch (`sandbox(p)` in `control.lua`). Without it edits become ghosts and
  preview ghosts are invisible; this regressed once when new Edit buttons skipped it.
- Edits are built at once. A template editor that shows the player's own edit as a ghost is broken.
- Previews (slot previews, "Only as Preview" references) are visible as ghosts, never part of the template, never
  counted as "contains".

**Windows**

- No new pop-up when the button or the window itself can show the state (the anchor button reads "Click an object…"
  while a click is awaited). *"an der Stelle hätte es überhaupt kein Pop-up gebraucht"* (Max, 2026-11-29)
- A pop-up that is needed opens beside the Edit window (`components.beside`), never detached in a screen corner.
- Every pop-up belongs to the Edit window and to what it shows. When that closes or shows something else, all its
  pop-ups close and a running pick ends (`close_children` in `control.lua`). A new pop-up is added to that list.
- Controls stay inside their row and window at every UI scale.

**The work queue**

- A failed step never leaves the UI dead without saying why and offering a way out on screen.
- A control that is enabled does something visible, or says why not. A control that cannot work is greyed out with
  the reason in its tooltip.

## When Max names one oddity

Fix the class, not the instance. He names one pop-up; check every pop-up. He names one way to open a template; check
every way. *"die Sachen, die ich dir sage, die komisch sind, die musst du schon global fixen … Lass dir doch mal nicht
alles aus der Nase ziehen."* (Max, 2026-11-29) Then write the rule above.

## Testing before a package goes to Max

Max expects a test run to be polishing, not bug hunting. "Fixed" means seen working in the state he plays in.

- `tools/sim-test/sim.py` (see its README) plays the GUI headless. It has two blind spots that have let regressions
  through: **it sees no pixels**, and **its player is in the god controller**, while Max's is a character who is
  switched into the map editor. Whatever depends on what is drawn, or on the controller, is unverified until checked
  on screen; say so in the report instead of "fixed".
- For every fix, test the path Max described, gesture by gesture through the UI, and compare the template's own
  objects before and after (count and positions), not just "no error in the log".
- For every new control, test: every way to reach it, closing its parent while it is open, switching template and
  workspace while it is open, and the undo of what it does.
- Run `tools/typecheck/check.sh` (type check against this machine's Factorio API, about 15 s). New code adds no
  finding; the count on 2026-11-29 was 111, most of them nil checks not yet looked through.
- Run the random-gesture test (`fuzz`) on the final state and report every finding, also the ones not fixed.
- Report per item: verified headless / not verifiable headless / not fixed. Never one "all fixed".

## Factorio facts that bit us

- Previews are ghosts of the separate force `Fabric Preview`; whether the player sees them depends on the controller.
- `can_place_entity{build_check_type=manual}` is the test for "does this object fit beside what stands there".
- Blueprint placement replaces what is in the way. Never place a reference or preview onto own objects without
  checking first.
- An underground belt's in/out side is its `type` field in the blueprint entity; drop it and the belt flips.
- `require` works only while `control.lua` loads; a debug command cannot `require` a module.
- A headless server crashes when a mod moves a logged-out player who owns a character into the editor.
