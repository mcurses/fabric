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
- A click on the map means the template's own object. Where a preview ghost or a reference's object lies over an
  own object, the own one is taken (`Slots.own_under`). *"wenn zwei Sachen auf der gleichen Stelle sind und eins
  davon ist der Preview, dann meine ich nie das Preview, sondern das, was da in meinem Template … tatsächlich drin
  ist"* (Max, 2026-11-29)
- The same holds for the cursor: the game selects a preview ghost over the real object under it, and a preview ghost
  cannot be mined ("item cannot be mined"). The selection is moved to the real object (`on_selected_entity_changed`
  in `control.lua`), so mining, rotating and opening act on it. *"i wanna remove the signal, not the ghost"*
  (Max, 2026-12-02)
- What the player builds inside an instance and no template has is the instance's own content: "Placed by hand",
  one closed line with a count. It is not a change, is never filed under a template or a slot because of where it
  stands, and "Discard Changes" never touches it. It gets into a template only when the player selects objects
  and names the template ("Stitch into…"); the objects then stay standing with what they hold. *"im real Game wäre
  es so, dass unglaublich viel Stuff placed by hand wäre … das soll dann schon einfach so eine eigene Category sein,
  die nicht ausgeklappt sind"* (Max, 2026-12-01)
- An own object identical to an object of a reference (same kind, spot, direction) stays the template's own. The
  game lets one be pasted over the other; the reference then counted it as its own and the next Stitch deleted it
  from the template (36 inserters of Science Exporter in Max's save). When the render changes who owns what, raise
  `RENDER_REV` in `runtime.lua`: areas built before are rendered once more from the stored template, never while
  they hold an unstitched edit.

**Instances side by side**

- An instance's square belongs to that instance. What a neighbour extends into it exists only so the rails work:
  it is built where the square has room and never removes or replaces anything there, neither template content
  nor what was placed by hand. A part without room is left out without a stop and without a red frame; the
  "Neighbors" row counts it ("2 parts have no room here") and its panel lists it with "Go there". It is tried
  again whenever the instance is rendered. The composition pasted an instance's parts in their order with
  "replace what is in the way", the neighbour last: creating Instance 2 took two curved rails and a chest of
  Bay spine out of Instance 1 and put two rail signals there. *"wenn ich eine Cell nebendran create, soll das
  niemals die umliegenden Cells kaputt machen"* (Max, 2026-12-01)
- A new rule for how instances are composed repairs the saves made before it, once, by itself, and tells the
  player (`neighbor_fill_rev` per instance, `needs_world_repair`). Work that was planned by the older version and
  comes out of a save runs as it was planned and is repaired after.
- A neighbour's rail signal stands in a square only where the game would let it stand beside the square's own
  rails (`can_place_entity` with `build_check_type=manual` on the scratch surface, signals after the rest).
  The lenient paste put it beside a slanted rail of Bay spine; in the World the two exclude each other, and
  the rail stayed left out for good. *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
- What Fabric built in a square by its own record is the instance's own, also where an older reading missed
  it (`CAPTURE_REV`, `complete_baseline` in `runtime.lua`). Missed, an edge signal showed as "Added" by the
  player, Discard would have removed it, and a re-render could neither replace nor build over it. A part that
  was left out stands for no object, so every render tries it again. In Max's save a rail signal stopped
  every Stitch, and after Retry Bay spine's diagonal rail stayed out under a Grid signal. *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
- An instance can be deleted as if it had never been created (trash button beside its name in the Edit window,
  asked in that row, `instance_delete.lua`). Everything on its square goes; what a neighbour reaches into the
  square stays, now outside every square, and the neighbours are composed again without it. Trains and vehicles
  are never removed; what was placed by hand goes too unless "Keep hand-placed" is chosen. Instant build checks
  everything before it removes anything and stops on what holds items or a red/green wire leading out, with
  "Leave it there"; robots get what stands marked, and the plan's ghosts, the nature marks under them, its robot
  requests, link roboport, red frames and map tag go at once. Every record keyed by an instance's number is
  renumbered (`remap_cells`); a new instance takes the lowest free "Instance N". A robot ghost that goes unbuilt
  takes its marks on trees and rocks with it (`RobotBuilder.release_nature`): a deleted instance left 113 trees
  marked. *"Ich habe jetzt eine Instance gebaut und ich würde die gerne restlos löschen, so als hätte ich sie nie
  gebaut."* (Max, 2026-12-06)

**The Template Library**

- The player is in the map editor whenever a template is open, no matter which button opened it. Every new way to
  open a template goes through the same switch (`sandbox(p)` in `control.lua`). Without it edits become ghosts and
  preview ghosts are invisible; this regressed once when new Edit buttons skipped it.
- Edits are built at once. A template editor that shows the player's own edit as a ghost is broken. One exception:
  a roboport of the base grid marked as a neighbour link stands there as a ghost of the player's own force, still
  the template's own (clicked, mined and counted as such, `Slots.own_under` and the cursor take it over a preview).
  *"im Grid Template sind die Links immer als Ghosts angezeigt"* (Max, 2026-12-06)
- Previews (slot previews, references added "Only as context") are visible as ghosts, never part of the template,
  never counted as "contains".
- What a reference shows includes what was chosen for its slots: drawn with it, built with it, hidden with it,
  checked for conflicts with it. In a template editor a slot choice takes effect when it is picked; there is no
  Apply step there. A second path that draws the same content separately gets none of this: Max chose Bayspine
  Provider for slot 1 of a previewed Bay spine, built the preview, and the slot stayed a ghost. (Max, 2026-11-29)
- A conflict is computed from what a preview is meant to show, not from the ghosts that still stand: the game
  removes a preview ghost the moment the player builds on its spot. What is shown is remembered (`area.wanted`),
  a removed ghost is put back, the own object is marked red, and the check runs right after every build or
  removal, against every preview ghost in the area whoever drew it. Only the template's own visible objects are
  marked; an identical own object on the spot is no conflict. *"da ist oben ein Belt, der eigentlich kollidieren
  müsste mit einer Schiene … die werden mir nicht angezeigt"* (Max, 2026-11-29)
- Adding a reference shows where it lands before it lands. A fixed position (Cell origin) offers the rotation in
  the dialog; "Place freely" removes the preview at the fixed position and puts the template itself at the cursor,
  where R rotates it. Only where nothing is built at once (robots, an attached save) is a spot selected instead,
  with the rotation from the dialog. The row of the reference not added yet shows it too when clicked: the dialog
  comes forward, the preview is switched on and the camera goes to the landing spot, or it says what is still to
  choose (`placement.locate`); it did nothing (fuzz; *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)). *"Jetzt habe ich den Ghost immer noch an der Stelle … Hab aber kein Preview,
  wo ich es eigentlich gerade hinplace."* (Max, 2026-12-02)
- Placing a reference freely never costs the template an object. The game pastes the cursor's template before
  Fabric sees it, and a shift-build replaces what is in the way; the template's own objects are therefore the
  ones captured before that paste (`placement.before`), and what of the reference does not fit stays a ghost.
  Captured after it, Bay spine lost two substations, three signals and a rail to a turned Refuel. (Max, 2026-12-03:
  *"yes build 1–4 and fix those five"*; `sim.py checks` places Refuel freely, turned, as a shift-build.)
- A reference lands exactly where its preview stood, at every rotation and on every tile. The cursor snaps the
  template to the 2-tile grid; the stored spot must be the snapped one, not the cursor's. Taken from the cursor,
  every click on an odd tile stored it one tile off. A fixed position can be moved by an offset beside the rotation
  (arrow buttons and arrow keys, 2 tiles a step, the grid rails need), and the preview follows each step. *"Der
  Ghost ist immer 1 versetzt zu dem, wie es dann wirklich geplaced wird"*, *"zu Rotation auch Offset, wo ich mit
  Pfeiltasten hoch und runter X und Y verschieben kann"* (Max, 2026-12-03)
- Whatever is shown beside the template (the base grid under it, a reference, a preview) can be switched off and on
  with one click, per reference with the eye on its row. Showing or hiding is display only: it is not a change, and
  the reference stays part of the template. *"If I reference a template, I want a simple toggle to show and hide it."*
  (Max, 2026-11-29)
- Every reference can be shown in three ways, chosen on its row: hidden, as ghosts, or really built (so the game
  shows its helpers for rails and stations). This too is display only: a preview that is built for a moment
  stays a preview, a contained reference shown as ghosts stays contained, and Stitch stores neither. *"manchmal ist
  es voll geil, wenn die Stationen … und die Rails wirklich gebaut sind … Aber dann will man das nur kurz haben und
  dann wieder ausschalten"* (Max, 2026-11-29)
- The base grid under a template is its grid template with everything that is part of it, so a template made part
  of the grid stands under every template on it, also where that template's own reference to it is hidden. The
  Base grid row names the grid and its parts, and a hidden row whose template stands anyway says so and points
  to that row (`in_base_grid` in `runtime.lua`). Max made Universal request part of The Grid; in Trash sender
  its context row said hidden while all of it stood there. *"Universal Request ist als Context Reference
  eingeblendet, aber hidden. Und trotzdem ist es komplett gebaut da."* (Max, 2026-12-06)
- The base grid has one row in the Edit window, like a reference row, and every grid control lives there: shown or
  hidden, built or ghosts (`t.grid_as`; ghosts are previews with conflicts marked like a reference's), and "Restore
  grid", which builds again what the player removed of the grid where the spot is free now, rails first, and never
  removes or replaces anything (`M.restore_grid` in `runtime.lua`). All of it is display only: the template's own
  objects and its pending count stay as they are. What of the grid could not stand when it was built is no gap the
  player made (`area.origin_out`). *"wenn ich ein Template bearbeite und ich lösche Teile vom Grid, einfach weil es
  more convenient ist, dann hätte ich gerne irgendwie in dem Edit Template Window so einen Button RestoreGrid oder
  sowas."*, *"Show grid only as ghosts. Damit haben wir eine komplette Grid-Zeile, die mehrere Funktionen hat."*
  (Max, 2026-12-06)
- The floor belongs to the grid: refined concrete or none, one switch on the Base grid row (`grid.floor`,
  `floor.lua`). Changing it is an edit (one pending change, stored for the grid by Stitch, undone by Discard), and
  every instance on the grid follows by itself in both build modes: Instant build lays the tiles, robots get tile
  ghosts, also while they still build the square. Only natural ground and landfill are floored; water, an ordered
  tile ghost and a floor anyone laid stay. "None" stops laying, it never takes a laid floor away. The floor is no
  change, never "Placed by hand", and a link roboport retires only once it stands. Instant build laid concrete and
  robots none, so Science Exporter's robot-built instances stood on grass; older saves get the floor ordered once,
  said in one line. *"Ich dachte, der Concrete gehört zum Grid dazu. Warum wird der denn da gebaut und da nicht?"*,
  *"yes build the floor setting on the grid row"* (Max, 2026-12-06)
- Whether a reference is part of the template is its own switch on the row (pressed in: part of it), apart from
  how it is shown. It is an edit like any other: one pending change, stored by Stitch, undone by switching back or
  Discard; the World follows at Stitch. A new reference starts as context: baking one in is the rarer wish and is
  chosen on purpose. A reference that contains the template cannot become part of it (greyed out, with the reason).
  Max found Universal request and Trash sender built in every Bay spine instance because the box was unticked by
  default: *"Das sind References, nicht Teile von dem Template. Die sollen doch nicht mitgebaut werden."*
  (Max, 2026-12-02: *"Beides, context als default und den Switch pro Row"*)
- One preview ghost per spot, shared by everything that draws previews (underlay, row hover, slot preview): draw
  with `G.show`, remove with `G.clear`, never destroy a preview ghost directly. Two drawers each placing their own
  set left only signals and stations after one of them cleared: Max's "nur solange ich über den Button hover" bug.
- Where two references want the same ground, the player chooses on the map which piece is built: the refused piece
  is a ghost, the cursor stays on it, and a left click with an empty hand keeps it (`fabric-keep-piece`); the other
  piece becomes the ghost. Clicking back undoes the choice without a trace. The choice is an edit on the reference
  rows (`wins`, stored by Stitch, undone by Discard), and the World leaves out exactly the pieces that lost
  (`drop`), so the editor and the World agree. The loser is placed last, so the winner's own rails stand first
  (a signal needs its rail). The panel lists the spots with "Go there". A choice that cannot be carried out says why: the chosen piece still
  has no room (the template's own objects stand there), or the row is older than the spot and is drawn anew
  (`choose_overlap` returns the reason); Bay spine's rail in Science Exporter was chosen, stayed a ghost under own
  inserters, and the click looked like nothing (fuzz; *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)). *"I want to choose the piece that wins"*,
  *"ich will es auswählen können, nicht Rails over win uh over Signals"*, *"I want to choose the piece on the map
  … I click the rail and say keep this one"* (Max, 2026-12-03)
- Every piece the editor refuses where two references overlap is left out in the World too (`drop`), chosen or
  not: the World pastes in its own order, and each paste replaces what is in its way, so it built the other piece.
  An instance whose parts do not all stand is rendered anew from them at the next Stitch, never patched by the
  difference between two lists of parts: the pieces a paste had replaced were on both lists and were never built.
  What the editor leaves out is recorded for the World whenever it renders a template without an unstitched
  reference edit and with every reference that is part of it built, and the World follows by itself
  (`fabric_drop_changed`); a save from before is rendered once. A reference hidden or shown as ghosts refuses
  nothing, and a context reference is not in the World: neither counts. Recorded with Bay spine hidden, the
  World swapped the pieces at every spot (fuzz).
  Max chose a signal in Exit lane and stitched; the World removed the rail and built neither. *"In der World …
  sind ja dann trotzdem die Teile nicht gebaut, die ich ausgewählt hatte."* (Max, 2026-12-04)
- A built reference is placed in an order that lets its parts fit: its rails first, then the rest, and what was
  refused gets a second look once the base grid stands (`settle_blocked`). Checking everything before anything was
  built refused every signal and station.
- Everything of the base grid under a template can be removed and built over by the player: poles, roboports,
  radars, rail signals, whatever reaches into the template. What he builds there is the template's own, also when
  it is the same kind of object. Grid parts he removed come back with the next re-render where the spot is free;
  his own objects are never replaced by them. *"die muss ich regelmäßig überschreiben, um damit zu bauen … nicht nur
  Poles … die, die ins Grid reinragen"* (Max, 2026-11-29)
- A template opened without an unstitched edit has every stored object standing in its area as its own; where
  one is missing, the area is rendered once more from the stored template (`area_misses_own` in `runtime.lua`).
  Science Exporter in Max's save missed 24 inserters while its editor baseline said "unchanged", and the editor
  listed 39 changes as "Deleted" that a Stitch would have carried out. *"well if you find bugs, fix them, without
  additional confirmation from me"* (Max, 2026-12-04)
- What is "not the template's own" is decided from the objects that stand there now (`live_excluded` in
  `runtime.lua`), never from a remembered list of name and position: a stale entry hides an own object built later.

**Windows**

- "World" in the top bar brings the player back where he looked in the World, at the same zoom, however he
  left it. The view was kept only when he left by the top bar, and the zoom never: after an Edit button he came
  back on the first instance, zoomed out (`contexts.world` in `workspaces.lua`). *"wenn ich auf World klicke oben
  in der Leiste, dann behält er meine vorherige Position nicht. Das muss gefixt werden."* (Max, 2026-12-05)
- No new pop-up when the button or the window itself can show the state (the anchor button reads "Click an object…"
  while a click is awaited). *"an der Stelle hätte es überhaupt kein Pop-up gebraucht"* (Max, 2026-11-29)
- A pop-up that is needed opens beside the Edit window (`components.beside`), never detached in a screen corner.
  It opens beside the pop-ups already open there too, never on top of one: the Reference dialog, its template
  picker and its position picker all opened at the same spot. (Max, 2026-12-03: *"yes build 1–4 and fix those
  five"*)
- Removing a reference asks in its own row (Remove / Cancel), in the words of where it stands: in the Library
  "Remove from Bay spine?", a pending edit that Discard undoes; in the World "Remove from this instance?". The
  pop-up it replaced said "this instance" inside a template. (Max, 2026-12-03: *"yes build 1–4 and fix those five"*)
- Every pop-up belongs to the Edit window and to what it shows. When that closes or shows something else, all its
  pop-ups close and a running pick ends (`close_children` in `control.lua`). A new pop-up is added to that list.
- E (and Escape) close Fabric's windows one per press, the newest first and the Edit window last, exactly as their
  close button does: closing keeps every pending edit. Never the Fabric controls, the tab bar, the instance status or
  the stopped panel. The newest window with a title-bar close is the player's opened GUI (`dismiss.lua`); the game's
  close of it counts only when E or Escape confirms it or nothing else opens, so opening an object over the Edit
  window keeps the window, and it is the opened GUI again when the object is closed. A new window with a title-bar
  close is covered by itself. *"implement: dismiss edit modals with e key (not the fabric controls, not the tab bar,
  not the instance status thing top right)"* (Max, 2026-12-06)
- Controls stay inside their row and window at every UI scale.
- A row's width is set in two places: where it is built (`ui.lua`) and in the tuning pass that runs after
  (`slot_tuning.lua`), and the tuning pass wins. A control added to a row needs its room in both; the slot preview's
  Edit button stuck out of the window through two packages because only the first was changed.
- A toggle shows its state: pressed in while on, and its tooltip says what is shown and what a click does.
- "N pending changes" and whether a template has an unstitched edit come from one comparison of its references
  (`R.refs_changed`): an unset switch and a switch set off are the same. The count compared them field by field,
  so switching a reference part of the template and back left "1 pending changes" with nothing to stitch.
  *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
- A number on screen is computed from the data whenever its cache is gone, never read as 0 from a missing list.
  Every re-render drops the template's change list; showing a reference as built then made the editor say
  "0 pending changes" and grey out View Changes with no reason while 1 edit was pending. (Max, 2026-12-03:
  *"yes build 1–4 and fix those five"*; `sim.py` now checks the count after every gesture.) The list behind
  "View Changes" compares against the same reading of the stored template as the count (`area.review_baseline`),
  never the stored snapshot: three pasted constant combinators came out emptied and marked "#instanced", and Science Exporter listed
  "3 pending changes" while it had none. Every row of that list says what changed; the references' row names
  the reference changes in words and is no click target (it was an empty row that did nothing). *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
  A Stitch makes what stands in the editor the stored state at once (`area.baseline`, `area.review_baseline`) and
  the count says 0 at once, also while the World's work behind it is still running or stopped: the editor's
  re-render waits in the queue behind that work, and a robot Stitch stopped on a storage tank left "1 pending
  changes" on screen for what was already stored (fuzz, seed 33).
- One fact, one place, one word. Before adding a label, ask what the row already says and through which control.
  A reference row says two things: whether the reference is part of the template (the word "(context)" behind
  its name when it is not) and how it is shown (the eye and the build button, nothing behind the name). Never a
  membership word that sounds like a display mode, never two brackets. *"was ist der Unterschied zwischen in
  Klammern Preview und … only as Ghosts. Also das ist irgendwie Duplicate … überhaupt zweimal Sachen in Klammern
  zu haben"* (Max, 2026-11-29)

**The work queue**

- What Fabric does every tick does not grow with the save: it reads what changed since the last tick, plus a
  fixed share of the rest in turn. Construction robots are read from the logistic networks (`robot_orders.lua`),
  and the whole surface is searched only every 300 ticks. The history follows only the actions that changed,
  plus 128 others each tick. A robot request's object is read again in rounds of 200. Max's save had 8339 history
  actions, 6774 open robot requests and 174 robots. Fabric took about 8 ms of every tick, with spikes up to 50 ms and
  0.5 s on load. It now takes about 1.2 ms, with spikes up to 30 ms. *"rn its lagging again, latest save"*
  (Max, 2026-12-06)
- A change in the World makes Fabric read again only the instance it lies in, and only when that instance's change
  list is on screen (camera on it, its rows, review or "Placed by hand" open), half a second after the last change
  there (`next_dirty_cell` in `control.lua`). Objects of another force (enemies, trees) and a closed window that
  showed no object change nothing. Reading one instance costs 50 to 280 ms. In Max's save, every robot build and
  every pentapod dying anywhere read all five instances, 0.7 to 1 s, every few seconds. *"latest save is
  stuttering so bad its unplayable … framerate feels like 60 for .5s then 1s freeze"* (Max, 2026-12-06)
- The World's parts in another order are the same World: the robot plan compares them as a set and has no work
  for them. Moving a slot reorders an instance's parts, and the plan saw every object as changed, so Instant build
  could not be switched on again ("could not confirm every placed entity").
- Robots get an instance's floor only once its parts stand (its robot plan closed), and only while no robot
  network that reaches its ground still has parts of an instance to build; then the floor is ordered whole, so the
  trains bring it in few full deliveries (`Floor.follow` in `floor.lua`). A floor already ordered where parts are
  still to be built is taken back (laid tiles stay) and ordered again once they stand. A ghost scanner passes the
  network's wants on to the trains and lists at most 1000 ghosts, in no order: the 13 000 floor ghosts ordered at
  once in Instance 11 of Max's save filled that list with concrete, the parts' items were never asked for, and the
  trains stood still. Parts to build means an open robot plan with ghosts still standing; an open plan with
  none holds nothing back. "Reaches" means the construction area, read at the square's centre, corners and edge
  middles: a scanner counts every ghost in it, also deep in the neighbouring square. Never in small paced orders:
  they make many small deliveries. The link roboport stays until the floor stands:
  robots and concrete come over it. Every ghost Fabric places for robots raises `script_raised_built`, so other
  mods learn of it at once; the scanner found unraised ghosts only in its five-minute rescan. *"Wenn ich den Ghost
  Scanner angucke, der die Requests an Cybersyn weiterleitet, dann steht ja immer so 300 Concrete und sonst nichts
  … Die meiste Zeit stehen die Trains ruhig, obwohl das ganze Ding bei weitem noch nicht fertig ist"*, *"a few
  hundred floor at once, das legt doch mein Train Network lahm. Ich will doch so wenig wie möglich Trains haben.
  Nicht so viele Deliveries wie möglich."* (Max, 2026-12-06)
- A new instance built by robots gets one link roboport, ever, toward one neighbour whose robots reach it
  (`link_ports.lua`). The player marks up to one roboport per side in the base grid (a switch per mark under
  "Neighbour links", an edit until Stitch); marked roboports are not built with the grid in the World. Created in
  robot mode, the new one gets the mark facing a neighbour as a ghost, built and powered from that neighbour's
  network; its status reads "Linked north to Instance 3 until built". Once every part stands, Fabric marks it for
  deconstruction and says so in one line. The link is never a change, never captured by a Stitch, never "Placed by
  hand", never replaces anything, and is not put back when the player removes it.
  A neighbour qualifies by its network, not its robot plan: a roboport in its square, with construction robots,
  whose construction area covers the mark's spot. A closed plan was asked for, and in Max's save every plan waited
  on a few inserters the game had cancelled, so Instance 8 beside a fully working Instance 3 got none.
  While the link cannot be placed (no mark toward a neighbour, no network reaching it yet, a taken spot) it waits:
  the reason is said once in the chat and stands in the instance status ("No link roboport yet"), and it is placed
  the moment it can, also when the player marks a roboport later. An instance whose own roboports already share a
  network with a neighbour needs none. Saves from before ask once for every instance still being built.
  *"wenn ich eine neue Cell mache, dann bleibt eine Verbindung in irgendeine Richtung immer connected, solange bis
  das Grid Template komplett gebaut ist und dann wird es automatisch deconstructed"*, *"jede neue Cell kriegt nur
  einen Link in eine Richtung, sonst wird es doppelt geliefert"*, *"no link was created for instance 8 in the
  latest save"* (Max, 2026-12-06)
- A robot plan closes once every step is built or left out; it never waits for good on a step nothing can finish.
  A robot's build counts by every ghost it holds an order for, not only its first order (`construct_targets` in
  `robot_orders.lua`): a robot that fetches the item from a chest beside the ghost picks it up and builds within
  one tick, so its first order was the pickup, and 25 built parts of five instances in Max's save waited for good
  ("cancelled or could not be proved"), no instance counted as finished and no link roboport retired. A step whose
  ghost is gone counts as built when its object of the same kind, direction and force stands there; with nothing
  there it is left out (map link in the chat, red frame, "No room" in its instance, tried again with the next
  Stitch). A ghost the player turned stays his and its step is left out. Open plans of older saves are settled
  once on load, with one line in the chat (`plan_repair_rev` in `robot_builder.lua`). *"well if you find bugs, fix
  them, without additional confirmation from me"* (Max, 2026-12-04)
- A failed step never leaves the UI dead without saying why and offering a way out on screen.
- Stopped work always offers a way on that does not need the obstacle gone ("Leave it there"), beside Retry.
  A stop the player cannot leave is not an error message, it ends the session. *"Das ist nicht nur so ein
  Whoopsie, das ist so, man kann halt jetzt nicht weiterspielen."* (Max, 2026-11-29) This holds for the check a
  world edit makes before it starts too: an object it may not remove stops it with a panel that says why, with
  Retry, "Leave it there" and "Cancel" (nothing changed), never a rejection that tells the player to type
  `/fabric retry` (`job.cancelable` in `jobs.lua`). A "Leave it there" choice lasts for the whole job, also for
  the step that carries the removals out (`left_in_place` in `builder.lua`). What is left there belongs to no
  template any more: it is the instance's own and shows under "Placed by hand" the moment the work is done (the
  finished job asks for the World to be read again, `job.world_dirty` in `jobs.lua`). After removing Universal
  request from Instance 3 with a delivery under way, its train stop and Cybersyn2 combinator stood there and
  "Placed by hand" still said "nothing" until the player changed something there. *"well if you find bugs, fix
  them, without additional confirmation from me"* (Max, 2026-12-04)
- Every action works with robots as with Instant build; build mode never switches a control off. Stitch from an
  instance's Patches stores the change and leaves that instance standing as it is (`keep_standing` in
  `runtime.lua`); the other instances get ghosts and deconstruction marks. Discard puts the instance back through
  robots (`robot_discard`): what the player added or moved is marked, what he removed or changed gets ghosts, a
  turn or a setting is put back at once, and the same removal rules hold as for every robot plan (fluid stops,
  with "Leave it there"). What was placed by hand is never touched: a ghost whose spot it takes waits, shown as a
  "Waits" row. The objects robots build are bound to the template again (`rebind_rebuilt`), and the change list is
  read again when the robot work closes. The Patches window said "Stitch and Discard are off while robots
  build", in orange. *"i want that with robots too"* (Max, 2026-12-06)
- A Cybersyn2 train stop is kept only for deliveries still under way: Cybersyn2 keeps completed and failed
  deliveries for 15 minutes, and they count for nothing (`active_deliveries` in `instant_retirement.lua`). The
  reason names what holds it (a delivery under way, a station that cannot be read). Removing Universal request
  from Bay spine stopped on a stop with 195 failed deliveries and one train waiting at a signal.
  *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
- A pole's power wire to the poles around it goes with the pole, however the pole is removed. The game draws that
  wire by itself when a pole is built, no template records it, and refusing it stopped every Instant removal of a
  slot that holds a substation ("it has a connection outside this change"). The game cannot tell that wire from one
  pulled by hand, so both go, as when the player mines the pole himself; a red or green circuit wire to something
  outside the change still stops the removal, with "Leave it there". (Max, 2026-12-02: *"yes fix it"*)
- An object Fabric built is recorded as the game built it, so Fabric finds it again and knows it as its own: a
  storage tank (steam engine, fusion reactor) has two directions only, and a turned one facing south stands as
  north (`S.built_direction` in `snapshots.lua`). Recorded as south, the four turned tanks of Fluid Requester in
  the second Bay spine of Exit lane had no owner, and keeping that slot inside stopped the Stitch with Retry as
  the only button. An object without an owner record is never removed: it stays, and the stop offers "Leave it
  there"; saves from before get the owners once (`complete_owners` in `runtime.lua`). *"well if you find bugs,
  fix them, without additional confirmation from me"* (Max, 2026-12-04)
- What cannot be built has the same way on: "Leave it out" beside Retry on every stop of a build. The object is
  left out like any part without room, listed with a map link, and tried again with the next Stitch. A rail that
  another track crosses is refused for other rails and signals, which lie on the rail layer, not the object
  layer; the search for what is in the way missed them, and the stop offered only Retry. *"stuck again in latest
  save"* (Max, 2026-12-03)
- Instant build and robots alike remove any kind of object that holds nothing (an empty tank, chest, pipe), not
  a list of kinds (`removal_blocker` in `builder.lua`). What holds something stops with that object and what it
  holds named ("it still holds 1200 water"), with "Leave it there" beside Retry. Robots carry items into the
  network, so in robot mode only fluid stops; at once, items stop too. Robot mode kept its own list of kinds, and
  a Stitch stopped on an empty storage tank with "no verified Fabric deconstruction policy" (fuzz, seed 33).
  *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
- Robots build what Instant build builds, links included: the Things links a template holds between its objects
  (a Cybersyn2 hub combinator and its stations) are recorded when the robot plan is made and made the moment both
  ends stand (`apply_links` in `robot_builder.lua`). One placed ghost per object drops every link, since the
  game makes a link only inside one paste. A link that cannot be made is said in the chat with both ends; it is
  never dropped silently. The robot plan refused every template with links ("Robot build cannot yet preserve
  linked Things entries"), as a stop with only "Dismiss", and Provider block (mall) could no longer be stitched.
  A refusal that comes before any work says that nothing was changed and what to do instead.
  *"why can i not edit the provider block mall?"* (Max, 2026-12-06)
- An infinity chest that a robot plan removes is removed at once: it fills itself, so robots could never empty
  it, and nothing is lost with it. Refused, the Stitch of Provider block (mall) that deleted one stopped.
  *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
- Instant build on wild land removes nature and enemies by itself (trees, rocks, cliffs, nests, worms, biters),
  on the new instance's square and wherever its parts reach beyond it. Anything else on the square refuses the
  click before any work starts and names the object with a map link; nothing is created half-way. Max created an
  instance among trees and nests, got "cannot build instance 2 on an occupied footprint" with Retry as the only
  button and could not go on. (Max, 2026-12-01: *"Nature and enemies"*; *"Das ist auch noch irgendwie so ein
  Dead End."*)
- Switching Instant build on while robots still build finishes every step that can be built at once and leaves
  out the rest, never refuses the switch as a whole (`complete_instantly` in `robot_builder.lua`): a left-out part
  is named with a map link and its cause, framed red, listed as "No room" in its instance and tried again with the
  next Stitch. The landfill ordered under a ghost over water is laid first. What the robot plan built and a later
  part of the composition has since taken the ground of stays the instance's own, never "Placed by hand"; a
  robot-built instance's tiles are no change. In Max's save one template's rail signal was planned where robots
  had already built another template's signal, turned the other way; the switch stayed off with "could not be
  built at once", and on the next try with "(0 steps)".
  *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
- A part that cannot be built because another part was left out before (an elevated rail whose support is
  missing) is left out too, never a stop: it is tried again with the next Stitch.
- The panel of stopped work is on screen with its reason and all its buttons at every UI scale, also when it
  comes out of a save (`keep_on_screen` in `jobs.lua`). The buttons were added to a panel placed for two lines
  at the lower edge and ended below the screen. *"its cut off"* (Max, 2026-12-01)
- A stopped panel that comes out of a save gets the buttons the present version offers
  (`refresh_stop_buttons` in `jobs.lua`): Max's save, stopped by the older version, showed only Retry and no
  "Leave it out". *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
- A red frame on a left-out object goes the moment the object stands; a mark never outlives its reason
  (`sweep_marks` in `jobs.lua`). Max created the next instance, the 254 left-out rails were built, and their
  frames stayed: *"da sind jetzt trotzdem ganz viele, ich kann hier nicht bauen, Dinger, obwohl das schon geklärt
  wurde"* (Max, 2026-12-01)
- Instant build clears nature and enemies from the whole land an instance's outward parts reach into, not only
  from under each part, and never inside an instance square. Existing saves are cleared once. *"da hatte die
  Bäume trotzdem stehen lassen und außen rum gebaut"* (Max, 2026-12-01)
- With Instant build off, a robot request is a shift-paste: trees, rocks and cliffs under a part are marked for
  deconstruction and its ghost stands (`S.request_ghosts`, build mode forced); nothing else is marked. A part still
  refused (enemies, an object that is not nature) is said once in the chat with a map link and its cause, framed
  red, and its ghost placed by itself when the spot is free. Switching Instant build on removes the marked nature
  under each ghost and builds it, in passes until nothing more stands. The plain paste left out every part with a
  tree under it, and only "Awaiting construction and clear footprints" said so. *"Wenn ich Instant Build aus habe,
  dann kommt sowas hier. Stattdessen erwarte ich sowas wie so ein Shift-Paste, dass die Sachen, die im Weg sind,
  für Deconstruction markiert werden, anstatt einfach Teile des Templates wegzulassen, die einfach silently
  gedroppt werden."* (Max, 2026-12-06)
  A part whose ghost cannot be placed is a conflict the player resolves, and Edit instance shows it at once: a
  "Waits" row under the changes of the template that wants it, with what is in the way read live (kind, facing,
  whose: "built by robots for The Grid", "placed by hand") and "Go there"; a dot on that template's row; "Robots
  wait on N parts" in the instance status; the job panel names the instance. Nothing is removed for it. Row, dot
  and red frame last exactly as long as the wait (`RobotBuilder.waiting`, `R.robot_waits`); a frame is never
  ended by an object of the same name on the spot, since the one in the way may be just that turned another way.
  In Max's save Instance 6 waited on a Science Exporter rail signal where The Grid's signal stood the other way,
  the cause was given as "the object it stands on is not built yet", and nothing in the instance said so.
  *"So it's a conflict that I as a human need to resolve before it can continue. That's fine. But if I click the
  edit instance window, will I know this right away? And is there an easy way to resolve it?"* (Max, 2026-12-06)
- What a hint promises works. The cursor said "Rotate and flip like a blueprint" for a template that may only turn
  (rail signals, train stops); a mirrored paste was then refused and the whole placement closed. The hint now names
  only what works, and a refused paste keeps the template in the cursor with the reason. (Max, 2026-12-03:
  *"yes build 1–4 and fix those five"*)
- A control that is enabled does something visible, or says why not. A control that cannot work is greyed out with
  the reason in its tooltip. A click while Fabric builds or is stopped says so at the cursor and brings the
  stopped panel forward; it returned without a word, and the fuzz found two dozen such silent clicks in Max's
  stopped save. A button that needs typed input stays grey until the field has some ("Apply placement" until both offsets are numbers),
  and until what was typed can work: "Bind Game blueprint" until exactly one writable blueprint in the Game library
  has that label and no edit is pending, with the reason in its tooltip (`label_problem` in `blueprint_records.lua`);
  it was enabled for any text and failed with "Game blueprint record is missing" (fuzz).
  A button that would open what is already open is grey and says it is open ("Edit Bay spine" while Bay spine
  is in the Edit window, and its tab at the top; "Template Library" while the player is there with nothing open; "+ New Category" while its pop-up is open; "Show Usages" while the usages are open beside it, where a second click
  drew the same list again). A name that only opens
  something when there is something (a slot's name with patches) is clickable only then. A button whose check
  is known before the click runs it then: "Unlink" is grey with the reason when another placement shares a
  position, instead of a stop. *"well if you find bugs, fix them, without additional confirmation from me"*
  (Max, 2026-12-04)
- Stopped work says on its own panel, as text, what is in the way (the object and where), not only in a tooltip
  or the chat. To find what is in the way, search by position without a radius: a radius search only finds
  objects centred on the spot and misses the roboport two tiles away that covers it.
- What keeps a rail signal from standing includes a signal beside it: two signals that guard the same rail end
  exclude each other without sharing ground, on the rail layer (`Builder.in_the_way_now`). An instance's
  templates are composed in order and a later one takes the ground, as the player builds over the base grid, so
  in Instance 4 of Max's save Provider block's signal stands where The Grid's would; nothing was named in the
  way, "Build it now" was offered, and its paste would have replaced the standing signal. *"well if you find
  bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
- A change stitched into a template may not fit in another place that uses the template (the Grid's roboport
  stands there). The work then goes on by itself: the object is left out in that place, nothing is removed for
  it, and the place shows it as a conflict: "No room" under the instance's changes, a message with a map link
  that names what is in the way. "Build it now" on that row builds the object once the spot is free, and is refused
  with the reason while it is not. What lies outside every instance square has no change list and is tried again
  with the next Stitch. (Max, 2026-11-30: *"do it"*, on the offer to carry on and show the conflict instead of
  stopping.)
- A row that needs the player to act somewhere else offers the way there on the row itself, and its button is
  named by what it does. A "No room" row has "Go there" (the camera jumps to the spot) and "Build it now", greyed
  out with what is in the way as long as the spot is taken; never a "Discard" that builds, and never a chat
  message as the only way to the spot. Nothing removes the obstacle for the player. *"is there a quick goto to
  resolve the issue? like a bbutton on the dialog?"* (Max, 2026-11-30) Every "Go there"
  goes through `world.go_there`: the spot is ringed for two seconds, and a click while the view already stands on it says so
  instead of doing nothing (fuzz). *"well if you find bugs, fix them, without additional confirmation from me"*
  (Max, 2026-12-04) A click on a reference row ("Click to locate and inspect") answers the same way: the reference
  is outlined in orange, and a click while the view already stands on it says so (`locate` in `world.lua`); in
  Exit lane a second click on Bay spine 1's row moved nothing and said nothing (fuzz).

**Slots**

- The slots of a template's references are its slots too: Exit lane's instances fill the slots of both Bay spines
  in it, listed under "From Bay spine 1/2". Every slot is passed on by default; a switch on the slot's line in the
  template editor keeps one inside (`slots_kept` on the reference, an edit until Stitch). A slot the template fills
  itself is not passed on. A passed fill goes down into the reference it belongs to (`Slots.split`), so it turns
  and mirrors with that reference. Anything that lists slots asks `Slots.list`, never `slot_definitions`. A reference that is only context is not in the World and passes nothing on: its switch is
  greyed out with that reason (the fuzz clicked it with no effect).
  *"in Exit Lane habe ich zwei Basebinds. Und alle diese Baseballs sollen auch in dem Template verfügbar sein …
  Per Default werden aber alle durchgereicht."* (Max, 2026-12-05)

- What fills a slot inside a template editor is a reference of that template tied to the slot (`ref.slot`,
  `Slots.fill`), for its own slots and for the slots of its references alike, with a reference's three switches:
  shown, ghosts or built, and part of it or context. A context fill only shows what could stand there; the slot
  stays open and is passed on. A fill that is part of the template fixes the slot: every instance builds it, the
  slot is no longer offered or passed on (`Slots.fixed`), and an instance's own choice for it no longer counts.
  The old display-only slot previews became context fills once (`migrate_slot_previews`). *"wir brauchen im
  Prinzip die gleichen Optionen wie für die References … Wenn ich aber irgendwas da drin fest verankere, sodass
  es Teil vom Template ist … dann wird der Slot natürlich nicht durchgereicht"* (Max, 2026-12-05)
- A slot's key is a number for a template's own slot and `'r<ref>.<key>'` for a slot passed on from a reference;
  whatever counts, compares or renumbers slot keys handles both. Comparing every key with the slot count failed
  "+ Add a Slot" and "Can be filled into a slot" on Exit lane after the slot had already been added, and sorting
  them failed "Placed by hand" (fuzz).
  *"well if you find bugs, fix them, without additional confirmation from me"* (Max, 2026-12-04)
- A slot anchor means an object, not a spot. When the player moves that object, the anchor follows it at Stitch,
  and the player is told. It follows only where it is clear which object is meant (all lost anchors of one kind
  fit again after the same shift, or one lost anchor has one candidate); otherwise the row asks for a new anchor.
  Max moved Bay spine's three stops 10 tiles and every slot went grey with "Commit or reselect the source
  anchor". (Max, 2026-11-30: *"yes"*, on "make anchors follow their object")
- One click never takes something out of the World. Deleting a slot asks first, in its own row (Delete / Cancel,
  the count of instances that lose what fills it), no pop-up; the question ends with the window's content.
  *"aus Versehen mit einem Klicken Slot gelöscht. Da hätte ich gerne eine Confirmation."* (Max, 2026-12-02)
- A slot's number is only its place in the list. Moving a slot or deleting one before it
  carries everything filed under its number along: anchor, preview, what each instance and each template fills
  into it, its changes. A move changes nothing in the World. A name the player gave stays; only a name never
  given ("Slot 3") follows the number. *"Handles an den Slot, dass ich die reordern kann. Und Renaming für Slots
  auch."* (Max, 2026-12-02)
- A slot is moved by dragging the grip on its row, over any number of places: it leaves its place and the slots
  between close up (`Slots.move` inserts, it does not swap two slots). Factorio drags only whole windows, so each
  grip is a small window laid over its row (`layout_slot_grips` in `ui.lua`), says while dragged where the slot
  will go, and drops when it rests. *"Ich muss die Spots reordern können auf … drag and drop handle."*
  (Max, 2026-12-05)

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
  It picks only a drop-down item other than the one shown: the game raises no event for the shown one, and picking
  "Base Grid" where it was already chosen was reported as a control that does nothing.
- Report per item: verified headless / not verifiable headless / not fixed. Never one "all fixed".

## Factorio facts that bit us

- Everything in `storage` is written into every save, and saving blocks the game. A log kept there holds counts
  and ids, never copies of what an event carries: the cut trace kept each blueprint's full mapping (Fabric's own
  captures make one about 100 times a minute), Max's save's script data grew to 815 MB and each save stood 27 s.
  *"saving also takes a long time"* (Max, 2026-12-06)
- Previews are ghosts of the separate force `Fabric Preview`; whether the player sees them depends on the controller.
- `can_place_entity{build_check_type=manual}` is the test for "does this object fit beside what stands there".
- Blueprint placement replaces what is in the way. Never place a reference or preview onto own objects without
  checking first.
- An underground belt's in/out side is its `type` field in the blueprint entity; drop it and the belt flips.
- `require` works only while `control.lua` loads; a debug command cannot `require` a module.
- A headless server crashes when a mod moves a logged-out player who owns a character into the editor.
- A rail ramp or rail support reads `minable == false` while elevated rails rest on it, although robots remove
  them in the right order. Test the entity's own `minable_flag` before refusing to remove one. Instant build
  that destroys directly removes the rails first and then what they rest on, and refuses a ramp only when a rail
  that stays rests on it; it refused every ramp, and adding a template stopped on one (fuzz, 2026-12-04).
- A LuaEntity is no table key: the same object found twice is two different keys (`a == b` holds, `t[a]` finds
  nothing for `b`). A set of objects is keyed by `unit_number` or name and position (`keyed` in `builder.lua`);
  every ignore set passed to `in_the_way` had ignored nothing.
- `find_entities_filtered{position=p}` finds what covers p; with `radius` it finds what is centred near p.
- A search cannot filter tile ghosts by their tile: `ghost_name` takes entity names only and a tile name stops the
  game with "Unknown entity name". Find the tile ghosts and compare `ghost_name` in Lua (`Floor.waiting`).
- A second rail ghost on a spot that already has one is refused, while ghosts of signals and train stops stack.
- A rail signal or train stop passes `can_place_entity` only when its rail stands. An inserter passes it on a spot
  where an identical inserter stands, and the paste returns the standing one.
- A blueprint drops a rail signal whose rail is not in it. A capture of a square therefore takes a margin around
  it and keeps only what stands inside (`S.capture`); without it, every signal at a square's edge on a rail just
  outside was missing from every reading of the World.
- Building by script (`create_entity`) does not raise `on_built_entity`; a test that builds this way must set the
  player's `template_dirty` itself or the edit is not seen.
- The game removes a ghost, also one of another force, when an object is built on its spot. A script can create
  a ghost over a standing object.
- A rail over a belt: `can_place_entity` says no with `build_check_type=manual`, yes with the default.
- Rail signals collide only on the rail layer, rails on rail and object. Two tracks that cross block each other
  without any object on the object layer: a cause search that looks only there finds nothing.
- A ghost's `bounding_box` (with its orientation) finds exactly the tiles a rail of any shape collides on. For a
  signal or a stop `can_place_entity` fails on many more tiles (their rail is missing), so the box decides what
  is marked.
- Other mods keep invisible helper objects beside some objects (cybersyn2 combinators). They are not selectable
  and a blueprint does not capture them; counts and conflict checks skip what is not `selectable_in_game`.
- A paste replaces a standing container by another kind of container (iron chest by wooden chest) without asking:
  fast replace. "Is something in the way" must be tested before the paste, not read from its result.
- `create_entity` by script ignores collisions; a test can build states no player can reach (a chest under a roboport).
- The game and other mods write onto an object after it is pasted (the circuit settings of a wired storage tank,
  a cybersyn2 combinator's tags). A newly built object is therefore recorded as the template has it, not as it
  stood right after the paste; recorded the other way, 8 to 12 untouched objects were listed as "Changed" after
  the next Stitch. (Max, 2026-11-30: *"yes fix it"*) Saves that already hold such a record are not repaired.
- Finished work overwrites a player's pending request for a new scan of the World (`s.world_dirty`). A one-time
  recount for older saves therefore waits until no work is under way.
- An instance is composed on a scratch surface by pasting its parts in order; a paste there replaces what is in
  the way (superforced). Whatever must not win is therefore filtered before its paste and pasted in normal mode
  (`fill_neighbors` in `runtime.lua`). The scratch surface holds template content only: what the player placed by
  hand has to be stood in there to hold its spot. A test compares the player's own objects, not the raw count.
- A context reference may contain the template being edited (Bay spine shown inside Universal request contains
  Universal request): its ghosts then lie on the template's identical own objects, which is not a conflict.
