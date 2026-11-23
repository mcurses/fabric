#!/usr/bin/env python3
"""Replayable scripted Fabric sessions using the headless acceptance fixture."""
import argparse
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

SOURCE = Path(__file__).resolve().parents[1]
SCHEMA = 1


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def files_in(path):
    return {
        p.relative_to(path).as_posix(): sha256(p)
        for p in sorted(path.rglob('*')) if p.is_file()
    }


def write_json(path, data):
    pending = path.with_suffix('.json.tmp')
    pending.write_text(json.dumps(data, indent=2) + '\n')
    pending.replace(path)


def make_cases(seed, count):
    cases = []
    for number in range(1, count + 1):
        source = '{}:{}'.format(seed, number).encode()
        variant = int.from_bytes(hashlib.sha256(source).digest()[:4], 'big')
        cases.append({'id': 'case-{:04d}'.format(number), 'seed': variant})
    return cases


def freeze_candidate(root, mod_source):
    candidate = root / 'candidate'
    candidate.mkdir()
    shutil.copytree(mod_source, candidate / 'mod')
    shutil.copytree(SOURCE / 'tests', candidate / 'tests')
    shutil.copy2(SOURCE / 'prepare-mods.py', candidate / 'prepare-mods.py')
    shutil.copy2(Path(__file__), root / 'simulation-driver.py')
    with (root / 'prepare-mods.log').open('w') as output:
        subprocess.run([sys.executable, str(candidate / 'prepare-mods.py'), str(candidate)],
                       stdout=output, stderr=subprocess.STDOUT, check=True, timeout=30)
    return candidate


def replay_candidate(root, manifest_path, engine_hash, case_id):
    manifest = json.loads(manifest_path.read_text())
    if manifest.get('schema') != SCHEMA:
        raise ValueError('Unsupported simulation manifest revision')
    if manifest['engine']['sha256'] != engine_hash:
        raise ValueError('Replay requires the exact Factorio executable from the manifest')
    if manifest['driver_sha256'] != sha256(Path(__file__)):
        raise ValueError('Replay requires the frozen simulation driver from the original campaign')
    source = manifest_path.parent / 'candidate'
    candidate = root / 'candidate'
    shutil.copytree(source, candidate)
    if files_in(candidate) != manifest['inputs_sha256']:
        raise ValueError('Replay inputs no longer match the original hashes')
    shutil.copy2(Path(__file__), root / 'simulation-driver.py')
    if case_id:
        manifest['cases'] = [case for case in manifest['cases'] if case['id'] == case_id]
    if not manifest['cases']:
        raise ValueError('No matching simulation cases')
    for case in manifest['cases']:
        if not re.fullmatch(r'case-\d{4,}', case['id']) or type(case['seed']) is not int or not 0 <= case['seed'] <= 4294967295:
            raise ValueError('Invalid case entry in the simulation manifest')
    manifest['replay_of'] = str(manifest_path)
    return candidate, manifest


def observations(path):
    entries = []
    if path.is_file():
        for line in path.read_text().splitlines():
            try:
                entries.append(json.loads(line))
            except json.JSONDecodeError:
                # Keep valid completed lines when Factorio crashes during a trace write.
                break
    return entries


def run_case(root, candidate, executable, case, parameters, lua):
    suite = root / case['id']
    workload = parameters.get('workload', 'builder')
    command = [
        sys.executable, str(candidate / 'tests/headless.py'),
        '--factorio', str(executable), '--suite', workload, '--' + workload + '-seed', str(case['seed']),
        '--frozen-mods', str(candidate / 'mods'), '--output', str(suite),
        '--ticks', str(parameters['ticks']), '--timeout', str(parameters['timeout']), '--lua', lua,
    ]
    log = root / (case['id'] + '.log')
    with log.open('w') as output:
        completed = subprocess.run(command, stdout=output, stderr=subprocess.STDOUT)
    detail_path = suite / 'results.json'
    detail = json.loads(detail_path.read_text()) if detail_path.is_file() else {}
    trace = suite / 'script-output' / (workload + '-observations.jsonl')
    entries = observations(trace)
    result = {
        'id': case['id'], 'seed': case['seed'], 'exit_code': completed.returncode,
        'passed': completed.returncode == 0 and detail.get('passed') is True,
        'log': log.relative_to(root).as_posix(),
        'profile': suite.relative_to(root).as_posix(),
        'observations': trace.relative_to(root).as_posix() if trace.is_file() else None,
        'input': next((event['data'] for event in entries if event['event'] == 'input'), None),
        'last_event': entries[-1] if entries else None,
    }
    if not result['passed']:
        result['error'] = detail.get('error', 'Runner did not complete with a passing result')
    return result


def run_cases(root, candidate, executable, manifest, args):
    cases = iter(manifest['cases'])
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        def start_next():
            case = next(cases, None)
            if case is not None:
                return pool.submit(run_case, root, candidate, executable, case, manifest['parameters'], args.lua)
            return None

        active = {future for future in (start_next() for _ in range(args.workers)) if future is not None}
        while active:
            completed, active = wait(active, return_when=FIRST_COMPLETED)
            for future in completed:
                yield future.result()
                next_future = start_next()
                if next_future is not None:
                    active.add(next_future)


def campaign(args):
    executable = args.factorio.expanduser().resolve()
    engine_hash = sha256(executable)
    engine = {
        'path': str(executable), 'sha256': engine_hash,
        'version': subprocess.check_output([str(executable), '--version'], text=True, timeout=15).strip(),
    }
    root = args.output.expanduser().resolve() if args.output else Path(tempfile.mkdtemp(prefix='fabric-simulation-'))
    if args.output:
        copied = [args.mod_source.expanduser().resolve(), SOURCE / 'tests']
        if args.replay:
            copied.append(args.replay.expanduser().resolve().parent / 'candidate')
        if any(source == root or source in root.parents for source in copied):
            raise ValueError('The campaign output directory must be outside the copied inputs')
        root.mkdir(parents=True)
    print('Campaign artifacts: ' + str(root), flush=True)
    results = {'schema': SCHEMA, 'passed': False, 'cases': []}
    try:
        if args.replay:
            replay = args.replay.expanduser().resolve()
            candidate, manifest = replay_candidate(root, replay, engine_hash, args.case)
            manifest['engine'] = engine
        else:
            candidate = freeze_candidate(root, args.mod_source.expanduser().resolve())
            manifest = {
                'schema': SCHEMA, 'engine': engine, 'campaign_seed': args.seed,
                'driver_sha256': sha256(Path(__file__)),
                'inputs_sha256': files_in(candidate),
                'parameters': {'ticks': args.ticks, 'timeout': args.timeout, 'workload': args.workload},
                'cases': make_cases(args.seed, args.runs),
            }
        write_json(root / 'manifest.json', manifest)
        for result in run_cases(root, candidate, executable, manifest, args):
            results['cases'].append(result)
            results['cases'].sort(key=lambda case: case['id'])
            write_json(root / 'results.json', results)
            print('{} seed {} {}'.format(result['id'], result['seed'], 'passed' if result['passed'] else 'failed'), flush=True)
        if sha256(executable) != engine_hash:
            raise RuntimeError('Factorio executable changed during the campaign')
        results['passed'] = all(case['passed'] for case in results['cases'])
    except Exception as error:
        results['error'] = str(error)
        raise
    finally:
        write_json(root / 'results.json', results)
    return results['passed']


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--factorio', type=Path, required=True)
    parser.add_argument('--mod-source', type=Path, default=SOURCE / 'mod')
    parser.add_argument('--output', type=Path, help='New campaign artifact directory')
    parser.add_argument('--seed', type=int, default=1, help='Campaign seed')
    parser.add_argument('--runs', type=int, default=3, help='Number of isolated scenarios')
    parser.add_argument('--workers', type=int, default=1, help='Maximum concurrent disposable engine processes')
    parser.add_argument('--workload', choices=['builder', 'robot'], default='builder')
    parser.add_argument('--ticks', type=int, default=6000)
    parser.add_argument('--timeout', type=int, default=120, help='Per-scenario engine limit in seconds')
    parser.add_argument('--lua', default='lua')
    parser.add_argument('--replay', type=Path, help='Read an earlier manifest and use its frozen inputs')
    parser.add_argument('--case', help='Replay only this case ID')
    args = parser.parse_args()
    if args.case and not args.replay:
        parser.error('--case requires --replay')
    if min(args.runs, args.workers, args.ticks, args.timeout) < 1:
        parser.error('--runs, --workers, --ticks, and --timeout must be positive')
    return args


if __name__ == '__main__':
    try:
        sys.exit(0 if campaign(parse_args()) else 1)
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
