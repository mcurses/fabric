# Fabric desktop acceptance on Mac Mini Refurbished

The case list comes from the copied Nauvis game's template library, compatible
Bay spine fillers, saved placement counters, and the authored entity counts.
The save has no per-action desktop history. Priorities use the reported cases
first and then common workflows and saved usage as an estimate. Each case has
its own fixture, steps, and outcome. Generate the list with `cases.py` and the
read-only inventory export.

| Cases | Workflows |
| ---: | --- |
| 432 | Slot hover and leave, stage, cancel, and apply in distinct Bay spine states |
| 275 | Library and template editing across the saved catalog |
| 170 | Instance placement, preview, movement, and removal |
| 120 | Six native UI actions on each of the 20 most numerous authored entity prototypes |
| 3 | Bay spine removal confirmation, Cancel, and title-bar close |

Pin the production ZIP, seed save and mod dependencies for each campaign.
Use a copy of the save and restorable fixtures on the Mini. Perform each
counted interaction in Factorio's actual window with pointer and keyboard
events. Record per case the fixture, ordered inputs, visual checks, result,
and screenshots before, during and after the interaction. Capture the map
and any relevant dialog in the same screenshot when possible. For plans,
check both the editor after Apply and the physical world during native work.
The runner also records the Factorio playfield with the system cursor and
clicks. It saves the input sequence and video timestamps for each case so the
montage can retain the interactions and skip the time spent settling or
checking screenshots. Configure `recording_region` if the Factorio window
changes size or position on the Mini.

For a passing case the local run keeps the three evidence screenshots and
the recording. The complete screenshot sequence remains on the Mini at
`mini_capture_directory` in that case's `passed.jsonl` record. Failed attempts
also keep their local screenshot sequence.

### Native actions

Use `focus_native.py` with the audited native fixture manifest and the same
archive and plan. A case-scoped checkpoint starts the normal character within
reach of its target and any stock or recovery chest. Pass its manifest alongside
the base manifests to `run_cases.py` and `ui_montage.py`. The case-scoped save
takes precedence for its case and keeps the original report hash as the source.

For GUI-0499 through GUI-0504, load the matching checkpoint and capture the
window before interacting. Measure two or more identifiable rail ground centers
at their world coordinates from the fixture manifest. Run `calibrate_native.py`
with that capture, the unobstructed playfield bounds, native UI scale, and each
world/pixel landmark. Coordinates use the capture's original pixel grid. Add the
emitted case to the runner calibration's `cases` object. Run local calibration
and Mini verification separately because the screenshots can have different
pixel sizes and the game client may use a different window or zoom.

On the Mini, enable **Pick ghost item if no items are available** under
**Settings → Interface** before loading the ghost case. For the first six,
`--first-straight-rail-batch` projects all six stationary starts from one
measured rail screenshot. Supply `--details` JSON with `common` and `cases`
objects. Use `common` for the inspector, deconstruction shortcut button and
park pixel. Use `cases` for the chest UI and same-zoom orientation captures.
The route visually verifies the green rail arrow before clicking it.

| Cases | Additional measurements from the actual UI |
| --- | --- |
| All six | Right-hand entity inspector bounds (`native_tooltip_region`), clear cursor park point, and projected target and protected pole hit points. Hover each before running. |
| GUI-0499, 0500, 0501, 0504 | `target_hit_point` on only the selected rail and `selection_region` covering that hit point while excluding the adjoining rail and pole. Record the red mark crop for mark and cancel. |
| GUI-0501 | Confirm `recovery_point` projects to the reachable storage chest. With its inventory open, measure the first slot's `chest_item_point`, `chest_tooltip_region`, and chest title region. |
| GUI-0502, 0503 | With the rail cursor held, measure the visible green `rail_arrow_point` on the authored neighbor and `rail_goal_point` committing exactly one horizontal rail. Record same-zoom genuine `orientation_reference` PNGs of the empty and occupied crops (ghost and body respectively), the screen-pixel `region`, direction `4`, and state. |
| GUI-0503 | Confirm `stock_point` projects to the reachable steel chest and that the native transfer key puts actual rail stock in the character inventory. |

The route checks sprite facing at the exact site. Use a `target_region` crop
tight to one rail, and confirm the neighboring rail does not acquire a second
piece or demolition mark. Calibration PNGs are separate from scored action
evidence.

Curved rail can have a viable hit point away from its world anchor. Set
`target_hit_point` at the selectable curve, `selection_region` around that
point, and `mark_region` around the demolition X. Where another rail crosses
the selection, include its mark location in `protected_removal_regions`.
For a checkpoint with a ghost-only planner, calibrate `planner_tool_point`
and `planner_tooltip_region` so the route can identify the configured tool
before making the exact cancellation selection. If the patch of ghost that
the planner can select differs from the inspector hit point, record it as
`selection_hit_point` within the selected rectangle.
For curved or elevated placement, `rail_goal_preview_region` can cover a
piece of the intended span away from the green arrow. The route then checks
that the span itself is green before committing the path.

A failed check keeps its exact screenshots and input trace. A correction
requires a successful repeat on the frozen release. Supplemental headless
coverage can diagnose a failure without counting toward the desktop total.
Publish the montage only after all 1,000 case IDs have verified desktop
evidence on the same build. Keep the uncut evidence and remove idle waits
from the montage.

## Native-entity checkpoints

Prepare the native-entity lane from the copied report save and frozen archive.

```sh
python3 desktop-qa/prepare_native.py \
  --factorio "$FACTORIO_BIN" --archive fabric-ui-playground.zip \
  --save player-autosave-1947.zip --plan desktop-cases.json --output native-fixtures
```

Each prototype has one production-only save with six labeled stations on Nauvis.
The fixture manifest maps the canonical setup to the save's SHA-256 and records
the six case IDs with exact target and neighbor units, orientation, coordinates,
stock, and robot availability. The setup copies rail geometry and connected
planner anchors from the actual Templates surface. Stock for the place station
sits in a separate steel chest. The finish-remove station has a private powered
construction network. The other stations have no available construction robots.

Run one scored desktop action from a fresh copy using the matching station.
The saved setup validates native placement and planner eligibility. Curves and
elevated track still require an actual rail-planner gesture that produces the
specified shape. Fixture preparation and headless checks do not score desktop
cases.

## Template Library checkpoints and runner

Use `prepare_library.py` on the pinned plan, archive, copied save, and dependency
profile. It stocks any saved native orders and waits for confirmation, preserving
the reported Bay assignments. The optional `--clear-bay` flag instead exercises
a new slot edit while those saved orders are in flight. It saves a production-only
disposable checkpoint in Instant build mode,
binds the first quickbar slot to Lamp, and reports camera-relative clear lamp
positions and underlay witness regions for the 19 authored editor areas. Source
or candidate files are read only. `needs_calibration` is a list of unscored map
witnesses that must be resolved before running those cases.

For each case, load the prepared `library.zip` using the Mini desktop driver and
let the initial workspace settle. Use
`calibrate_library_desktop(desktop, case, manifest, calibration, vision)`
to verify the live screenshot and project the saved witness regions.
The calibration accepts the measured `display_scale`, `capture_size` and
`playfield` in screenshot pixels. Use `library.templates` keyed by template ID
for measured camera or region adjustments. If a UI panel
covers a witness, recalibrate its map region using the focused desktop preview
before starting; the route checks live screenshot differences and will reject an
unproven marker. In the remote driver, call `run_library_case` using the shared
`capture`, `push`, and `type_text` backend. The optional compiled
`screen_text.swift` executable supplies Vision text bounds. The routes select
actual labeled controls, keep before/action/after captures, and raise `RouteError`
if an expected visual check fails. For a fixture with one publication, the
version-list route first places a real lamp and stitches the change. Its
before capture then shows the current publication just before opening the
history dropdown. Start each named case from the pinned checkpoint so
rename, draft, slot, and history edits cannot leak across cases.

Use GUI-0101, GUI-0204, GUI-0331, and GUI-0643 to pilot category browsing,
Show Usages, metadata save, and history. Each starts from an independent load
of the pinned library checkpoint. Category and metadata checks verify the
exact card below its original category heading and fixture count. Show
Usages checks the selected template and a visible usage row or empty state.
History checks the prior and current publication in the expanded picker and
the unchanged selected publication after dismissing it.

### Library and placement pilot on the Mini

1. Match the running installation, report save, plan, and fixture hashes in
   the runner. Measure the live capture size and Factorio display scale.
2. Run GUI-0055 to verify the Bay spine Collection card and its exact tooltip.
   Continue with GUI-0381 to verify the blue Template Library underlay appears
   again after two real toggles. Establish the lamp tile separately with
   GUI-0482 if testing draft publication.
3. Run GUI-0053 to verify the exact Bay spine row in the Add a Template draft.
   Confirm the starting title is Placement QA. Run GUI-0100 to verify the
   Bayspine Requester hover, no active placement, and cleanup on leave.
4. Provide `robot_hover_region` around visible preview geometry, away from
   UI panels. The .3.8 Requester local witness occupied approximately
   `[.399, .301, .554, .737]` of the raw capture and changed from 0% to
   28.14% back to 0% blue. Check the actual Mini frame before using that
   projection. Give Instant placement its own `instant_hover_region` and
   thresholds measured with the native ghost artwork.
5. Retain the distinct raw before, hover, and leave PNGs for each scored case.
   A camera move alone cannot pass the robot hover check. Resume subsequent
   cases from their exact fixture.

For a placement confirmation, calibrate `placement_point` for the real
placement gesture. Give `construction_witness` an actual entity's `point`
and native inspector `caption`, plus `ghost_region` if that Factorio tooltip
doesn't label the ghost. The committed reference and native inspector must
both be visible. For rotation and move-cancel, provide
`rotation_preview_region` or `move_preview_region` around visible blue
footprints. Move-cancel also reopens the placement dialog and compares the
original saved offset.

### Running a native station through the desktop adapter

Load the pinned save in the owned Mini session. Focus the station named
`QA <action>` before taking the scored before capture. The coordinates in the
fixture manifest are world coordinates. Measure the actual camera center and
pixels per tile in the Mini screenshot before projecting them into mouse
coordinates.

```python
from native_routes import calibrated_native_fixture, run_native_case

fixture = calibrated_native_fixture(
    case, native_manifest, playfield, display_scale,
    camera_position=station_camera_world, pixels_per_tile=measured_zoom,
    calibration=observed_calibration,
)
evidence = run_native_case(desktop, case, fixture, vision)
```

The backend uses the same screenshot and real input interface as library routes.
It accepts the optional modifier as the last item in a click or drag tuple.
The route produces distinct before, action, and after capture paths and the
starting fixture SHA-256. The campaign wrapper records the other input hashes
and saves failed captures separately.

When called by `run_cases.py`, `adapter.start_case` can return that calibrated
view directly. It can also return `playfield`, `display_scale`,
`camera_position`, and `pixels_per_tile` with optional `camera_pixel` and
`calibration`. The shared runner binds those measurements to the matching
native station and keeps the exact case plan and starting save pinned.

Calibrate the native tooltip region from the visible entity inspector. Use a
separate stock and recovery calibration if the default projections are obscured
by game panels. For a finish-remove case, measure `chest_item_point` and
`chest_tooltip_region` from the actual chest UI. For directional builds, capture
genuine oriented and empty reference screenshots at the same zoom and provide
`orientation_reference` with `present`, `empty`, `region`, `direction`, and
`state`. Measure `rotate_steps` for the held item. A rail build uses the
calibrated green `rail_arrow_point` at a saved connected endpoint and a
`rail_goal_point` for the prescribed native path. A rail removal requires its
actual `target_hit_point` and a `selection_region` that isolates it from neighboring
track. Captures used for calibration do not count as scored desktop cases.
