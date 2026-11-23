# Fabric simulation pilot

This driver runs scripted players and checks their world outcomes in a real headless Factorio engine. Each case uses a new disposable profile. The regular Builder workload publishes through `fabric-v1`, waits on job status, reloads midway through a publication, and verifies that inventories, circuit wires, local overrides, and unrelated blockers survive.

Each case seed varies the placement of the draft, the number of retained chests, their fixture stock, and which instance has the local override. The harness constructs native Factorio fixtures and submits Fabric actions through its public command interface. The pilot gives external player and observer agents a deterministic workload and a trace format.

From `ui-playground`, run a campaign:

```sh
python3 simulation/run.py --factorio "$FACTORIO_BIN" --seed 37 --runs 3
```

Use `--workload robot` for the native robot scenario. Its seed varies template size, placement row, partial restock, and robot count at two separate work sites. The script checks that native work leaves the edit queue available, including while another GUI edit runs, and exercises supersession before construction and during a native demolition flight. Use `--workers 4` to run up to four independent headless engines concurrently.

Use the same Factorio 2.1.24 installation and prototype dependencies as the headless regression suite. The driver freezes the Fabric mod, test runner, scenarios, and dependency archives once per campaign. Use `--mod-source` to supply an unpacked candidate and `--output` to choose a new artifact directory.

## Replay

Replay a case against its original files and engine binary:

```sh
python3 "$CAMPAIGN/simulation-driver.py" \
  --factorio "$FACTORIO_BIN" \
  --replay "$CAMPAIGN/manifest.json" --case case-0002
```

Omit `--case` to replay the campaign. The replay verifies the frozen source and dependency hashes.

- `manifest.json` records source hashes, executable hash and version, case seeds, and execution bounds.
- `results.json` records per-case status, selected fixture inputs, final observation and failure descriptions.
- Each `case-*` directory retains the Factorio log, profile, and a workload-specific `script-output/*-observations.jsonl`. The trace records real game ticks, public commands, request status, world observations and checkpoints. Robot traces include native construction and deconstruction event details.

A campaign returns a failing exit status if any case fails. To check evidence retention, run a single case with `--ticks 1`. Factorio hits the tick limit and the runner records the missing completion marker as a failure.

## Delivered demo campaign

`demo.py` runs the exact mod archive and demo save in separate scratch profiles. A default run distributes 104 seeded cases across saved slot editing, placement editing, collection metadata and usage inspection, rejected requests, and successful queued metadata saves. Each case records assertions against the real save. On the Nauvis demo, each case also verifies that only Nauvis and the Templates world remain visible.

```sh
python3 simulation/demo.py --factorio "$FACTORIO_BIN" --archive "$FABRIC_MOD_ZIP" \
  --save "$FABRIC_DEMO_SAVE" --workers 3
```

Use `--workflow native --cases 1` with the same archive and save to author and place a small template in the delivered world, provide native robot material, then verify deconstruction returns the item. Use `--workflow slotapply --cases 1` on a pre-slot demo to drive Bay spine Slot 1 and Bayspine Requester through the real GUI and confirm Apply returns while native orders remain. Use `--workflow slotcycle --cases 1` to continue through Clear and confirm robots mine each of the exact bodies created by the first Apply. Use `--workflow slots2 --cases 1` to apply Bay spine Slot 2 while Slot 1 has both native bodies and pending ghosts, then check the exact Grid roboport is mined and robots place the replacement belts after restock. Use `--workflow reportremove --cases 1` with the copied 19:47 report save to drive the real Bay spine Remove dialog, reopen Add a Template while demolition continues, and verify the previously blocked train stop is mined by a robot. Use `--workflow unblock --cases 1` with the saved stalled .3.1 profile to confirm that its pending native work survives migration while a new GUI edit goes through. Replay a recorded case with the campaign's frozen `demo-driver.py`, its `manifest.json`, and `--case case-0001`. The campaign hashes both supplied inputs before and after the run.

## Mac Mini desktop evidence

The desktop campaign records real OS interactions separately from the headless workflows.
Each evidence record carries its canonical case ID, observed checks, OS capture method,
archive SHA-256, report source save SHA-256, and its own starting fixture SHA-256.
Before, action, and after captures use paths relative to the evidence root.
Each case also needs an MP4 or WebM recording with explicit active
`video_ranges` and an ordered OS input trace. Each range uses `start_seconds`
and `end_seconds` measured from the beginning of the raw recording.

Once all 1,000 canonical desktop cases have passed on the same final inputs, build the
condensed MP4 and browsable screenshot index. Install FFmpeg with H.264 support
and ffprobe before exporting.

```sh
python3 simulation/ui_montage.py RUN/passed.jsonl \
  --plan desktop-cases.json --archive fabric-ui-playground.zip --save report-source.zip \
  --fixtures BAY_FIXTURES/fixtures.json --fixtures OTHER_FIXTURES/fixtures.json
```

Until then, keep the raw captures and result records. The montage builder checks the full
canonical case list, passed results, expected verification count, recorded input hashes,
and distinct underlying evidence files. Each result must include `fixture_save_sha256`
matching its canonical setup in a pinned fixture manifest. The manifests use
`archive_sha256`, `source_save_sha256`, and `fixtures`. The Bay manifest from
`desktop-qa/prepare_bays.py` supplies `assignments` and `sha256` for its checkpoints.
Other fixture entries specify `family`, `setup`, and `sha256` in their manifests.

The MP4 defaults to at least 1.5 seconds per case. It brackets the compressed
active intervals with the before and after screenshots and includes case
captions. The checksum index records each case's starting fixture, evidence
hashes, and first frame in the montage.
