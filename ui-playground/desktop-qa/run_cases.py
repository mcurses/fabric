#!/usr/bin/env python3
"""Run pinned visual cases sequentially through the Mac Mini desktop adapter."""
import argparse
from collections import Counter
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import subprocess
import sys
import time

sys.dont_write_bytecode = True
from bay_routes import run_bay_case
from library_routes import Vision, RouteError, run_library_case
from mini_recording import Recording
from native_routes import bind_native_view, manifest_station, run_native_case
from placement_routes import run_placement_case
from prepare_bays import digest


MAC_MINI = 'Mac-Mini-Refurbished'
ROUTES = {'bay-slots': run_bay_case, 'template-library': run_library_case,
          'instance-placement': run_placement_case, 'native-entities': run_native_case}


def records(path):
    if path.exists():
        for line in path.read_text().splitlines():
            if line.strip():
                yield json.loads(line)


def append(path, value):
    with path.open('a') as stream:
        stream.write(json.dumps(value, ensure_ascii=False) + '\n')


def key(family, setup):
    return family, json.dumps(setup, sort_keys=True, separators=(',', ':'))


def open_fixtures(manifests, archive, source, plan=None):
    fixtures = {}
    for manifest in manifests:
        data = json.loads(manifest.read_text())
        if data['archive_sha256'] != archive or data['source_save_sha256'] != source:
            raise ValueError(f'Fixture input hashes changed for {manifest.name}')
        if plan and data.get('plan_sha256', plan) != plan:
            raise ValueError(f'Fixture plan hash changed for {manifest.name}')
        for row in data['fixtures']:
            if 'family' in row:
                binding = key(row['family'], row['setup'])
            else:
                binding = key('bay-slots', {'assignments': row['assignments']})
            if row.get('case_id'):
                if plan and data.get('plan_sha256') != plan:
                    raise ValueError(f'Case-specific fixture does not pin the plan: {manifest.name}')
                binding = (*binding, row['case_id'])
            path = (manifest.parent / row['save']).resolve()
            if digest(path) != row['sha256']:
                raise ValueError(f'Fixture contents changed: {path}')
            if binding in fixtures and fixtures[binding][0] != path:
                raise ValueError(f'Conflicting fixtures for {binding}')
            fixtures[binding] = (path, row, data)
    return fixtures


def fixture_for(case, fixtures):
    binding = key(case['family'], case['setup'])
    match = fixtures.get((*binding, case['case_id'])) or fixtures.get(binding)
    if match is None and case['family'] == 'bay-slots':
        match = fixtures.get(key('bay-slots', {'assignments': case['setup']['assignments']}))
    if match is None:
        raise RouteError('No saved fixture matches this case')
    return match


def load_adapter(path):
    spec = spec_from_file_location('fabric_mini_desktop_adapter', path)
    if not spec or not spec.loader:
        raise ValueError('The Mac Mini desktop adapter cannot be loaded')
    module = module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def normalize_captures(captures, case_root, output):
    result = {}
    roles = ('before', 'action', 'after')
    if 'settled' in captures:
        roles += ('settled',)
    for role in roles:
        path = Path(captures[role]).resolve()
        if not path.is_file() or path.stat().st_size == 0 or case_root not in path.parents:
            raise RouteError(f'{role} screenshot was not captured inside this exact case attempt')
        result[role] = path.relative_to(output).as_posix()
    if len(set(result.values())) != len(roles):
        raise RouteError('Each screenshot role must identify a separate OS capture')
    return result


def run(args):
    plan = json.loads(args.plan.read_text())
    cases = {row['case_id']: row for row in plan['cases']}
    if plan['case_count'] != 1000 or len(cases) != 1000:
        raise ValueError('Expected the pinned exact 1,000-case plan')
    wanted = args.case or list(cases)
    if len(set(wanted)) != len(wanted) or not set(wanted) <= set(cases):
        raise ValueError('Choose unique IDs from the canonical case plan')
    archive, source, plan_hash = digest(args.archive), digest(args.save), digest(args.plan)
    fixtures = open_fixtures(args.fixture, archive, source, plan_hash)
    calibration = json.loads(args.calibration.read_text())
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    passed_file, attempts_file = output/'passed.jsonl', output/'attempts.jsonl'
    recorded = list(records(passed_file))
    if any(row['archive_sha256'] != archive or row['save_sha256'] != source or row['plan_sha256'] != plan_hash
           for row in recorded):
        raise ValueError('Resume requires the same build, report save and exact case plan')
    wanted_set = set(wanted)
    for row in recorded:
        case_id = row['case_id']
        if case_id in wanted_set:
            _, pinned, _ = fixture_for(cases[case_id], fixtures)
            if row.get('fixture_save_sha256') != pinned['sha256']:
                raise ValueError(f'{case_id}: resume requires the same pinned fixture')
            if not row.get('video_ranges') or not (output / row.get('video', '')).is_file():
                raise ValueError(f'{case_id}: resume requires its real interaction recording')
    already_passed = {row['case_id'] for row in recorded}
    adapter = load_adapter(args.adapter).connect(args.archive, calibration)
    if adapter.machine != MAC_MINI or adapter.archive_sha256 != archive:
        raise ValueError('The real Mini adapter must confirm the loaded build and machine identity')
    vision = Vision(recognizer=args.recognizer or calibration.get('recognizer'))
    outcomes = Counter()
    for case_id in wanted:
        if case_id in already_passed:
            continue
        case = cases[case_id]
        family = case['family']
        case_root = output / case_id / str(time.time_ns())
        case_root.mkdir(parents=True)
        row = {'case_id': case_id, 'title': f'{case["action"]} · {case["target"]}', 'machine': adapter.machine,
               'archive_sha256': archive, 'save_sha256': source, 'plan_sha256': plan_hash,
               'capture_method': adapter.capture_method}
        recording = None
        try:
            path, detail, manifest = fixture_for(case, fixtures)
            if family == 'native-entities':
                if manifest.get('plan_sha256') != plan_hash:
                    raise RouteError('The native starting fixtures were prepared for a different case plan')
                manifest_station(case, manifest)
            desktop, view = adapter.start_case(case, path, detail, manifest, case_root)
            row['fixture_save_sha256'] = detail['sha256']
            if family == 'native-entities':
                view = bind_native_view(case, manifest, view)
            with Recording(desktop) as recording:
                desktop.recording = recording
                if family == 'instance-removal':
                    verified = adapter.run_removal_case(desktop, case, view, vision)
                else:
                    verified = ROUTES[family](desktop, case, view, vision)
            if family == 'native-entities' and verified.get('fixture_save_sha256') != detail['sha256']:
                raise RouteError('The native route did not verify the pinned starting save')
            if len(verified['checks']) < len(case['checks']):
                raise RouteError('The UI route did not verify every required check')
            row.update(result='passed', checks=verified['checks'],
                       captures=normalize_captures(verified['captures'], case_root, output))
            row.update(recording.evidence(output, row['captures']))
            row['mini_capture_directory'] = desktop.capture_archive
            desktop.compact_capture_copies({output / name for name in row['captures'].values()})
            append(passed_file, row)
        except (OSError, RouteError, subprocess.SubprocessError, json.JSONDecodeError) as error:
            row.update(result='failed', error=str(error), evidence=case_root.relative_to(output).as_posix())
            if recording is not None and recording.path.is_file():
                try:
                    row.update(recording.evidence(output))
                except RouteError:
                    pass
        append(attempts_file, row)
        outcomes[row['result']] += 1
        print(f'{case_id}: {row["result"]}' + (f' · {row["error"]}' if 'error' in row else ''), flush=True)
        if row['result'] != 'passed' and not args.keep_going:
            break
    return 1 if outcomes['failed'] else 0


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('plan', 'archive', 'save', 'output', 'adapter', 'calibration', 'recognizer'):
        parser.add_argument('--'+name, required=name != 'recognizer', type=lambda value: Path(value).resolve())
    parser.add_argument('--fixture', required=True, action='append', type=lambda value: Path(value).resolve())
    parser.add_argument('--case', action='append')
    parser.add_argument('--keep-going', action='store_true')
    sys.exit(run(parser.parse_args()))
