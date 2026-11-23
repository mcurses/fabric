#!/usr/bin/env python3
"""Validate an OS-driven Fabric UI campaign and export its condensed evidence video."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from html import escape
from math import isfinite
from os.path import relpath
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from urllib.parse import quote


CAPTURE_ROLES = ('before', 'action', 'after')
WITNESS_ROLES = ('action', 'settled', 'after')
AUDITED_PLAYBACK_0311 = Path(__file__).with_name('montage-witnesses-0311.json')
OUTCOMES = {'passed', 'failed', 'blocked'}
CASE_COUNT = 1000
MACHINE = 'Mac-Mini-Refurbished'
FPS = 30
STYLE = """
:root{font:16px/1.5 system-ui,sans-serif;color-scheme:dark;background:#151a1e;color:#edf1f2}
body{margin:2rem auto;max-width:95rem;padding:0 1rem} a{color:#80ddf4} h1,h2{line-height:1.2}
article{border:1px solid #475359;border-radius:.55rem;margin:1rem 0;padding:1rem;background:#20282e}
article h2{margin:.2rem 0}.status{font-weight:bold;text-transform:capitalize}
.passed{color:#a1e7a5}.failed{color:#ffad9e}.blocked{color:#f1d596}
.frames{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(15rem,100%),1fr));gap:.75rem}
figure{margin:0} img,video{width:100%;height:auto;background:#111517}
figcaption{margin:.25rem 0;text-transform:capitalize}
nav ol{display:flex;flex-wrap:wrap;gap:1.25rem;padding-left:1rem}
"""


def read_jsonl(path):
    for line_number, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip():
            continue
        try:
            yield json.loads(line)
        except ValueError as error:
            raise ValueError(f'{path.name}:{line_number}: {error}') from error


def file_evidence(root, relative, role):
    raw = Path(relative)
    path = (root / raw).resolve()
    try:
        in_run = path.relative_to(root)
    except ValueError:
        raise ValueError(f'{role} evidence escapes the run folder: {relative}') from None
    if raw.is_absolute() or not path.is_file():
        raise ValueError(f'{role} evidence must identify a file inside the run folder: {relative}')
    with path.open('rb') as stream:
        signature = stream.read(16)
        if role == 'video':
            valid = signature[4:8] == b'ftyp' or signature.startswith(b'\x1aE\xdf\xa3')
        else:
            valid = signature.startswith((b'\x89PNG\r\n\x1a\n', b'\xff\xd8\xff'))
        if not valid:
            raise ValueError(f'{role} evidence has an unsupported file signature: {relative}')
        digest = sha256(signature)
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return {'file': in_run.as_posix(), 'sha256': digest.hexdigest()}


def setup_key(family, setup):
    if not isinstance(family, str) or not family or not isinstance(setup, dict):
        raise ValueError('A fixture must identify a case family and setup object')
    return family, json.dumps(setup, sort_keys=True, separators=(',', ':'))


def load_fixtures(paths, identities):
    fixtures, pins = {}, []
    for path in paths:
        raw = path.read_bytes()
        manifest = json.loads(raw)
        if (manifest['archive_sha256'] != identities['archive_sha256']
                or manifest['source_save_sha256'] != identities['save_sha256']):
            raise ValueError(f'{path.name}: fixture manifest uses different campaign inputs')
        plan = identities.get('plan_sha256')
        if plan and manifest.get('plan_sha256', plan) != plan:
            raise ValueError(f'{path.name}: fixture manifest uses a different case plan')
        pins.append({'file': path.name, 'sha256': sha256(raw).hexdigest()})
        for row in manifest['fixtures']:
            if 'family' in row and 'setup' in row:
                key = setup_key(row['family'], row['setup'])
            else:
                # prepare_bays.py fixtures pin the three pre-applied slot choices.
                key = setup_key('bay-slots', {'assignments': row['assignments']})
            if row.get('case_id'):
                if plan and manifest.get('plan_sha256') != plan:
                    raise ValueError(f'{path.name}: case-specific fixture does not pin the plan')
                key = (*key, row['case_id'])
            digest = row['sha256']
            if not isinstance(digest, str) or not re.fullmatch(r'[a-f0-9]{64}', digest):
                raise ValueError(f'{path.name}: invalid SHA-256 for fixture {key}')
            if key in fixtures and fixtures[key] != digest:
                raise ValueError(f'{path.name}: conflicting fixture definitions for {key}')
            fixtures[key] = digest
    return fixtures, pins


def verify_fixture(case, registry):
    setup = case['setup']
    family = case['family']
    key = setup_key(family, setup)
    digest = registry.get((*key, case['case_id'])) or registry.get(key)
    if (digest is None and family == 'bay-slots' and setup.get('host_template') == 3
            and set(setup) == {'host_template', 'assignments', 'slot', 'choice'}):
        digest = registry.get(setup_key(family, {'assignments': setup['assignments']}))
    if digest is None:
        raise ValueError(f'{case["case_id"]}: no pinned fixture covers the canonical setup')
    return digest


def interval(item, case_id, kind):
    start, end = item['start_seconds'], item['end_seconds']
    if any(not isinstance(value, (int, float)) or isinstance(value, bool) or not isfinite(value)
           for value in (start, end)) or start < 0 or end <= start:
        raise ValueError(f'{case_id}: invalid {kind} interval')
    return start, end


def video_ranges(event, case_id):
    ranges = event.get('video_ranges', [])
    if not isinstance(ranges, list):
        raise ValueError(f'{case_id}: video_ranges must be a list of active intervals')
    end = 0
    clips = []
    for item in ranges:
        start, stop = interval(item, case_id, 'active video')
        if start < end:
            raise ValueError(f'{case_id}: active video intervals must be ordered and nonoverlapping')
        clips.append((start, stop))
        end = stop
    return clips


def capture_brackets(event, frames, case_id):
    brackets = event.get('capture_brackets', {})
    if not isinstance(brackets, dict):
        raise ValueError(f'{case_id}: capture_brackets must map screenshot roles to intervals')
    for role, value in brackets.items():
        if role not in frames or role == 'video':
            raise ValueError(f'{case_id}: no screenshot for timing role {role}')
        interval(value, case_id, 'screenshot')
    return brackets


def playback_witnesses(path, identities, cases, omitted=()):
    if path is None:
        if not AUDITED_PLAYBACK_0311.is_file():
            return None
        path = AUDITED_PLAYBACK_0311
        explicit = False
    else:
        explicit = True
    raw = path.read_bytes()
    sidecar = json.loads(raw)
    if any(sidecar.get(key) != value for key, value in identities.items()):
        if explicit:
            raise ValueError(f'{path.name}: playback witnesses pin a different campaign')
        return None
    if sidecar.get('version') != 1 or not isinstance(sidecar.get('cases'), dict):
        raise ValueError(f'{path.name}: unsupported playback witness sidecar')
    by_id = {case['case_id']: case for case in cases}
    for case_id, recorded in sidecar['cases'].items():
        if case_id in omitted:
            continue
        case = by_id.get(case_id)
        if (not case or recorded['fixture_save_sha256'] != case['fixture_save_sha256']
                or recorded['video_sha256'] != case['frames']['video']['sha256']):
            raise ValueError(f'{case_id}: playback witness pins a different recording or fixture')
        windows = recorded['windows']
        if not isinstance(windows, list) or not windows:
            raise ValueError(f'{case_id}: playback witness sidecar requires measured windows')
        last = 0
        for witness in windows:
            role = witness['role']
            start, last_end = interval(witness, case_id, 'playback witness')
            if role == 'recovery':
                # Older finish-remove records can prove the chest only in the
                # original recording, whose file and fixture hashes are pinned.
                point = witness.get('observed_seconds')
                names = (witness.get('item_caption'), witness.get('container_caption'))
                matched = (case.get('native_recovery') and 'capture_sha256' not in witness
                           and isinstance(point, (int, float)) and not isinstance(point, bool)
                           and start <= point < last_end
                           and all(isinstance(name, str) and name.strip() for name in names))
            else:
                matched = (role in WITNESS_ROLES and role in case['frames']
                           and witness.get('capture_sha256') == case['frames'][role]['sha256'])
            if not matched or start < last:
                raise ValueError(f'{case_id}: playback witness must match ordered, pinned native evidence')
            last = last_end
        case['playback_witnesses'] = windows
    return {'file': path.name, 'sha256': sha256(raw).hexdigest()}


def verify_cases(events, root, identities, planned, registry):
    seen_ids, seen_files = set(), set()
    verified = []
    for event in events:
        case_id = event['case_id']
        if not isinstance(case_id, str) or not case_id.strip() or case_id in seen_ids:
            raise ValueError(f'Invalid or repeated case ID: {case_id!r}')
        seen_ids.add(case_id)
        if case_id not in planned:
            raise ValueError(f'{case_id}: not listed in the canonical plan')
        fixture_sha = verify_fixture(planned[case_id], registry)
        if event.get('fixture_save_sha256') != fixture_sha:
            raise ValueError(f'{case_id}: recorded starting fixture does not match the canonical setup')
        if event.get('machine') != MACHINE:
            raise ValueError(f'{case_id}: expected a desktop interaction on {MACHINE}')
        if any(event.get(key) != expected for key, expected in identities.items()):
            raise ValueError(f'{case_id}: evidence was captured on a different archive or starting save')
        title, result, checks = event['title'], event['result'], event['checks']
        if not isinstance(title, str) or not title.strip() or result not in OUTCOMES:
            raise ValueError(f'{case_id}: provide a descriptive title and a supported outcome')
        if (not isinstance(checks, list) or not checks
                or any(not isinstance(check, str) or not check.strip() for check in checks)):
            raise ValueError(f'{case_id}: include at least one observed verification')
        method = event.get('capture_method')
        if not isinstance(method, str) or not method.strip():
            raise ValueError(f'{case_id}: identify the OS capture method')
        actions = event.get('actions')
        if (not isinstance(actions, list) or not actions
                or any(not isinstance(action, list) or len(action) < 2
                       or action[0] not in ('click', 'right', 'move', 'scroll', 'key', 'hold', 'drag', 'type')
                       for action in actions)):
            raise ValueError(f'{case_id}: an ordered OS input trace is required')
        captures = event['captures']
        if not isinstance(captures, dict):
            raise ValueError(f'{case_id}: captures must map before/action/after to files')
        ranges = video_ranges(event, case_id)
        if not ranges or not event.get('video'):
            raise ValueError(f'{case_id}: real interaction video with active intervals is required')
        if any(not captures.get(role) for role in CAPTURE_ROLES):
            raise ValueError(f'{case_id}: provide distinct before, action and after screenshots')
        native_recovery = planned[case_id]['family'] == 'native-entities' and planned[case_id]['action'] == 'finish-remove'
        roles = ('before', 'action', 'settled', 'after')
        frames = {role: file_evidence(root, captures[role], role) for role in roles if captures.get(role)}
        if native_recovery and 'settled' not in frames and captures.get('recovered_item'):
            frames['settled'] = file_evidence(root, captures['recovered_item'], 'settled')
        brackets = capture_brackets(event, frames, case_id)
        frames['video'] = file_evidence(root, event['video'], 'video')
        for frame in frames.values():
            if frame['file'] in seen_files:
                raise ValueError(f'{case_id}: evidence file already assigned to an earlier frame: {frame["file"]}')
            seen_files.add(frame['file'])
        case = {'case_id': case_id, 'title': title, 'result': result, 'checks': checks,
                'capture_method': method, 'fixture_save_sha256': fixture_sha,
                'actions': actions, 'video_ranges': ranges, 'frames': frames,
                'capture_brackets': brackets}
        if native_recovery:
            case['native_recovery'] = True
            if 'settled' in frames:
                case['settled_follows_after'] = True
        verified.append(case)
    return verified


def relative_url(output, evidence_root, relative):
    return quote(Path(relpath(evidence_root / relative, output)).as_posix(), safe='/')


def render_case(case, root, output):
    case_id, title, result = (escape(case[key]) for key in ('case_id', 'title', 'result'))
    frames = []
    for role, frame in case['frames'].items():
        url = relative_url(output, root, frame['file'])
        label = escape(f'{case["case_id"]} {role}')
        if role == 'video':
            frames.append(f'<figure><video controls preload="none" src="{url}"></video>'
                          f'<figcaption><a href="{url}">Recording</a></figcaption></figure>')
        else:
            frames.append(f'<figure><a href="{url}"><img loading="lazy" src="{url}" alt="{label}"></a>'
                          f'<figcaption>{role}</figcaption></figure>')
    checks = ''.join(f'<li>{escape(check)}</li>' for check in case['checks'])
    return (f'<article id="{case_id}"><h2>{case_id} · {title}</h2>'
            f'<div class="status {result}">{result}</div><ul>{checks}</ul>'
            f'<div class="frames">{"".join(frames)}</div></article>')


def page(title, body):
    return ('<!doctype html><html lang="en"><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width, initial-scale=1">'
            f'<title>{escape(title)}</title><style>{STYLE}</style>'
            f'<body><main><h1>{escape(title)}</h1>{body}</main></body></html>\n')


def run_media(command, timeout=90):
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=timeout)
    if result.returncode:
        raise ValueError(f'{Path(command[0]).name}: {result.stderr.strip()}')
    return result.stdout


def still_frame_counts(case, frames):
    holds = {'before': max(4, frames // 5), 'action': max(7, frames // 6),
             'after': max(4, frames // 5)}
    if 'settled' in case['frames']:
        holds['settled'] = max(5, frames // 8)
    return holds


def playback_order(case):
    # Render real inputs and independently sampled outcomes in temporal order.
    # The original input list and its intervals remain the proof of interaction.
    ranges = list(case['video_ranges'])
    anchors = {}
    for role, bracket in case.get('capture_brackets', {}).items():
        if role in ('action', 'settled'):
            start, end = bracket['start_seconds'], bracket['end_seconds']
            if end - start <= 1:
                anchors[role] = (start + end) / 2
    for witness in case.get('playback_witnesses', []):
        start, end = witness['start_seconds'], witness['end_seconds']
        ranges.append((start, end))
        anchors[witness['role']] = (start + end) / 2
    merged = []
    for start, end in sorted(ranges):
        if merged and start <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], end)
        else:
            merged.append([start, end])
    recovery_last = case.get('settled_follows_after')
    holds = [(anchors.get(role, float('inf')), role) for role in ('action', 'settled')
             if role in case['frames'] and not (role == 'settled' and recovery_last)]
    holds.sort()
    ordered = [('before', None)]
    for start, end in merged:
        while holds and holds[0][0] < end:
            anchor, role = holds[0]
            if start < anchor < end and min(anchor - start, end - anchor) >= .1:
                ordered.append(('video', (start, anchor)))
                start = anchor
            elif anchor > start:
                break
            holds.pop(0)
            ordered.append((role, None))
        ordered.append(('video', (start, end)))
    ordered.extend((role, None) for _, role in holds)
    ordered.append(('after', None))
    if recovery_last:
        ordered.append(('settled', None))
    return ordered


def clip_frame_counts(ranges, frames):
    if 2 * len(ranges) > frames:
        raise ValueError('More active intervals than frames fit in the action window')
    lengths = [end - start for start, end in ranges]
    total = sum(lengths)
    spare = frames - 2 * len(ranges)
    counts, previous, elapsed = [], 0, 0
    for length in lengths:
        elapsed += length
        current = round(elapsed / total * spare)
        counts.append(2 + current - previous)
        previous = current
    return counts


def render_segment(ffmpeg, ffprobe, case, root, target, frames, size):
    media = case['frames']
    presentation = playback_order(case)
    ranges = [window for role, window in presentation if role == 'video']
    stills = still_frame_counts(case, frames)
    counts = iter(clip_frame_counts(ranges, frames - sum(stills.values())))
    width, height = size
    common = (f'scale={width}:{height}:force_original_aspect_ratio=decrease,'
              f'pad={width}:{height}:(ow-iw)/2:(oh-ih)/2:black,setsar=1,format=yuv420p')
    options, filters, streams = [], [], []

    def append(path, count, interval=None):
        index = len(streams)
        if interval:
            start, end = interval
            options.extend(['-ss', str(start)])
            duration = end - start
            timing = f'trim=duration={duration:.9f},setpts=(PTS-STARTPTS)*{count / FPS / duration:.9f},'
        else:
            timing = 'setpts=PTS-STARTPTS,'
        options.extend(['-threads', '1', '-i', str(path)])
        # Clone tail frames only inside the prescribed window. This compensates for
        # screens recorded at a lower frame rate and for the single-frame image input.
        filters.append(f'[{index}:v:0]{timing}fps={FPS},{common},'
                       f'tpad=stop_mode=clone:stop={count},trim=end_frame={count},setpts=PTS-STARTPTS[s{index}]')
        streams.append(f'[s{index}]')

    recording = root / media['video']['file']
    duration = float(run_media([ffprobe, '-v', 'error', '-show_entries', 'format=duration',
                                '-of', 'default=nw=1:nk=1', str(recording)]).strip())
    last_capture = max((item['end_seconds'] for item in case.get('capture_brackets', {}).values()), default=0)
    if not isfinite(duration) or max(ranges[-1][1], last_capture) > duration + 0.05:
        raise ValueError('Playback interval extends beyond the recorded video')
    for role, window in presentation:
        if role == 'video':
            append(recording, next(counts), window)
        else:
            append(root / media[role]['file'], stills[role])
    filters.append(''.join(streams) + f'concat=n={len(streams)}:v=1:a=0[joined]')
    filters.append(f'[joined]setpts=N/({FPS}*TB)[out]')
    run_media([ffmpeg, '-nostdin', '-hide_banner', '-loglevel', 'error', '-filter_complex_threads', '1',
               *options, '-filter_complex', ';'.join(filters), '-map', '[out]', '-an', '-r', str(FPS),
               '-c:v', 'libx264', '-preset', 'ultrafast', '-threads', '1', '-crf', '22',
               '-frames:v', str(frames), str(target)])


def case_spans(cases, minimum_frames):
    spans = []
    start = 0
    for case in cases:
        motion_slots = sum(role == 'video' for role, _ in playback_order(case))
        frames = max(24, minimum_frames)
        while frames - sum(still_frame_counts(case, frames).values()) < 2 * motion_slots:
            frames += 1
        end = start + frames
        spans.append((start, end))
        start = end
    return spans


def timestamp(frame, separator):
    milliseconds = round(frame * 1000 / FPS)
    seconds, milliseconds = divmod(milliseconds, 1000)
    minutes, seconds = divmod(seconds, 60)
    hours, minutes = divmod(minutes, 60)
    return f'{hours:02}:{minutes:02}:{seconds:02}{separator}{milliseconds:03}'


def encode_montage(ffmpeg, ffprobe, cases, root, output, spans, workers, size=(1280, 720)):
    with TemporaryDirectory(prefix='segments-', dir=output) as temporary:
        scratch = Path(temporary)
        segments = [scratch / f'{number:04}.mp4' for number in range(1, len(cases) + 1)]

        def encode(item):
            case, path, (start, end) = item
            try:
                render_segment(ffmpeg, ffprobe, case, root, path, end - start, size)
            except (OSError, ValueError, subprocess.TimeoutExpired) as error:
                raise ValueError(f'{case["case_id"]}: {error}') from error

        with ThreadPoolExecutor(max_workers=workers) as pool:
            for _ in pool.map(encode, zip(cases, segments, spans)):
                pass
        # MP4 container durations are rounded to milliseconds. Give concat
        # cumulative frame-based boundaries to avoid drift at case transitions.
        with (scratch / 'parts.txt').open('w') as listing:
            for part, (start, end) in zip(segments, spans):
                microseconds = round(end * 1_000_000 / FPS) - round(start * 1_000_000 / FPS)
                listing.write(f'file {part.name}\nduration {microseconds / 1_000_000:.6f}\n')
        for name, separator, header in (('cases.srt', ',', ''), ('cases.vtt', '.', 'WEBVTT\n\n')):
            with (output / name).open('w') as subtitles:
                subtitles.write(header)
                for index, (case, (start, end)) in enumerate(zip(cases, spans)):
                    title = ' '.join(case['title'].split()).replace('-->', '→')
                    label = f'{case["case_id"]} · {title}'
                    if name.endswith('.vtt'):
                        label = escape(label)
                    subtitles.write(f'{index + 1}\n{timestamp(start, separator)} --> {timestamp(end, separator)}\n{label}\n\n')
        target = output / 'fabric-desktop-montage.mp4'
        run_media([ffmpeg, '-nostdin', '-hide_banner', '-loglevel', 'error', '-f', 'concat', '-safe', '1',
                   '-i', str(scratch / 'parts.txt'), '-i', str(output / 'cases.srt'),
                   '-map', '0:v:0', '-map', '1:0', '-c:v', 'copy', '-c:s', 'mov_text',
                   '-metadata:s:s:0', 'title=Fabric case IDs', '-disposition:s:0', 'default',
                   '-movflags', '+faststart', str(target)], timeout=600)
        probe = json.loads(run_media([ffprobe, '-v', 'error', '-select_streams', 'v:0', '-show_entries',
                                     'stream=nb_frames,duration_ts,time_base', '-of', 'json', str(target)]))
        stream = probe['streams'][0]
        expected = spans[-1][1]
        count = int(stream['nb_frames'])
        if count != expected:
            raise ValueError(f'Encoded montage contains {count} frames instead of {expected}')
        numerator, denominator = map(int, stream['time_base'].split('/'))
        if int(stream['duration_ts']) * numerator * FPS != expected * denominator:
            raise ValueError('Encoded montage duration does not match its cumulative frame budget')
    return target


def write_index(directory, root, output, cases, page_size, report):
    links = []
    for start in range(0, len(cases), page_size):
        chunk = cases[start:start + page_size]
        title = f'Fabric UI cases {start + 1}–{start + len(chunk)}'
        name = f'page-{start // page_size + 1:03}.html'
        cards = ''.join(render_case(case, root, output) for case in chunk)
        (directory / name).write_text(page(title, '<p><a href="index.html">Montage index</a></p>' + cards))
        links.append(f'<li><a href="{name}">{title}</a></li>')
    title = ('Fabric UI evidence montage · passed cases' if report['scope'] == 'passed-only'
             else 'Fabric UI evidence montage')
    (directory / 'index.html').write_text(page(title,
        f'<p>{report["recorded"]:,} of {report["planned"]:,} planned desktop cases verified and included.</p>'
        '<video controls preload="metadata" src="fabric-desktop-montage.mp4">'
        '<track default kind="captions" src="cases.vtt" srclang="en" label="Case IDs"></video>'
        '<p><a href="fabric-desktop-montage.mp4">Download MP4</a></p>'
        f'<nav><ol>{"".join(links)}</ol></nav>'
        '<p><a href="evidence-audit.json">Starting fixtures, raw evidence and checksums</a></p>'))
    (directory / 'evidence-audit.json').write_text(json.dumps(report, indent=2) + '\n')


def build(args):
    manifest = args.results.resolve()
    root = args.evidence_root.resolve() if args.evidence_root else manifest.parent
    output = args.output.resolve() if args.output else root / 'montage'
    plan_bytes = args.plan.read_bytes()
    plan = json.loads(plan_bytes)
    planned = plan['cases']
    by_id = {case['case_id']: case for case in planned}
    if plan['case_count'] != CASE_COUNT or len(planned) != CASE_COUNT or len(by_id) != CASE_COUNT:
        raise ValueError(f'The canonical plan must contain exactly {CASE_COUNT} distinct case IDs')
    identities = {'archive_sha256': sha256(args.archive.read_bytes()).hexdigest(),
                  'save_sha256': sha256(args.save.read_bytes()).hexdigest(),
                  'plan_sha256': sha256(plan_bytes).hexdigest()}
    registry, pins = load_fixtures(args.fixtures, identities)
    cases = verify_cases(read_jsonl(manifest), root, identities, by_id, registry)
    actual = {case['case_id']: case for case in cases}
    passed_only = getattr(args, 'passed_only', False)
    omitted = set(by_id) - set(actual)
    if not passed_only and omitted:
        raise ValueError(f'Expected all {CASE_COUNT} canonical cases, found {len(actual)}; '
                         f'{len(omitted)} missing and 0 unexpected')
    if not actual:
        raise ValueError('The passed-only montage requires at least one passing canonical case')
    cases = [actual[case['case_id']] for case in planned if case['case_id'] in actual]
    failed = [case['case_id'] for case in cases if case['result'] != 'passed']
    if failed:
        if passed_only:
            raise ValueError(f'{len(failed)} supplied cases did not pass; every supplied row must pass')
        raise ValueError(f'{len(failed)} cases did not pass; montage requires {CASE_COUNT}/{CASE_COUNT}')
    for case in cases:
        expected = by_id[case['case_id']]['checks']
        if len(case['checks']) < len(expected):
            raise ValueError(f'{case["case_id"]}: fewer recorded checks than the canonical plan requires')
    witness_pin = playback_witnesses(getattr(args, 'witnesses', None), identities, cases, omitted)

    ffmpeg, ffprobe = shutil.which('ffmpeg'), shutil.which('ffprobe')
    if not ffmpeg or not ffprobe:
        raise ValueError('Install FFmpeg and ffprobe before exporting the verified montage')
    if output.exists():
        raise FileExistsError(output)
    spans = case_spans(cases, round(args.case_seconds * FPS))
    output.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(prefix='.fabric-montage-', dir=output.parent) as temporary:
        staged = Path(temporary) / 'montage'
        staged.mkdir()
        video = encode_montage(ffmpeg, ffprobe, cases, root, staged, spans, args.workers)
        for case, (start, end) in zip(cases, spans):
            for role, frame in case['frames'].items():
                if file_evidence(root, frame['file'], role)['sha256'] != frame['sha256']:
                    raise ValueError(f'{case["case_id"]}: raw evidence changed during encoding')
            case['montage_start_frame'] = start
            case['montage_end_frame'] = end
            case['montage_playback'] = [
                {'role': role, **({'start_seconds': window[0], 'end_seconds': window[1]} if window else {})}
                for role, window in playback_order(case)
            ]
        report = {'scope': 'passed-only' if passed_only else 'complete', 'planned': len(planned),
                  'recorded': len(cases), 'omitted': len(omitted),
                  'outcomes': {'passed': len(cases)}, 'machine': MACHINE,
                  'inputs': identities, 'plan_sha256': sha256(plan_bytes).hexdigest(),
                  'fixture_manifests': pins, 'cases': cases,
                  'playback_witness_sidecar': witness_pin,
                  'video': {'file': video.name, 'frames': spans[-1][1], 'fps': FPS,
                            'sha256': file_evidence(staged, video.name, 'video')['sha256']}}
        write_index(staged, root, output, cases, args.page_size, report)
        staged.rename(output)
    print(f'{output / video.name} and {output / "index.html"} '
          f'({len(cases):,} of {len(planned):,} planned cases verified and included)')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('results', type=Path, help='JSONL evidence emitted by the OS UI runner')
    parser.add_argument('--evidence-root', type=Path)
    parser.add_argument('--output', type=Path, help='New output directory, defaults to montage inside the run')
    parser.add_argument('--plan', type=Path, required=True, help='Canonical 1000-case desktop-cases.json')
    parser.add_argument('--archive', type=Path, required=True, help='Final exact Fabric archive')
    parser.add_argument('--save', type=Path, required=True, help='Exact report source save for all derived fixtures')
    parser.add_argument('--fixtures', type=Path, action='append', required=True,
                        help='Pinned setup-to-save hash manifest; repeat for each fixture generator')
    parser.add_argument('--witnesses', type=Path,
                        help='Optional case and media-pinned playback outcome intervals')
    parser.add_argument('--passed-only', action='store_true',
                        help='Export a nonempty subset of canonical passing cases')
    parser.add_argument('--case-seconds', type=float, default=1.5,
                        help='Minimum screen time per case, 0.3–5 seconds')
    parser.add_argument('--workers', type=int, default=4, help='Parallel video encoding processes')
    parser.add_argument('--page-size', type=int, default=20)
    args = parser.parse_args()
    if args.page_size < 1 or args.workers < 1 or not .3 <= args.case_seconds <= 5:
        parser.error('Use positive page size and workers, and 0.3–5 seconds per case')
    try:
        build(args)
    except (OSError, KeyError, TypeError, ValueError, subprocess.TimeoutExpired) as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
