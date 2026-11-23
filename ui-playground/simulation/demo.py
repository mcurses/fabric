#!/usr/bin/env python3
"""Headless workflow shards on copies of the delivered Factorio mod ZIP and save."""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from zipfile import ZipFile

SOURCE = Path(__file__).resolve().parents[1]
WORKFLOWS = ('slot', 'reference', 'collection', 'negative', 'metadata')
EXTRA_WORKFLOWS = {
    'native': ('demo-material', 'demo-native'),
    'recovery': ('demo-slot-recovery', 'demo-slot-recovery'),
    'slotapply': ('demo-slot-recovery', 'demo-slot-fresh'),
    'slotcycle': ('demo-slot-recovery', 'demo-slot-cycle'),
    'slots2': ('demo-slot-recovery', 'demo-slots-overlap'),
    'slothov': ('demo-slot-preview', 'demo-slot-preview'),
    'provider': ('demo-slot-preview', 'demo-mixed-provider'),
    'unblock': ('demo-unblock', 'demo-unblock'),
    'remove': ('demo-material', 'demo-remove-dialog'),
    'reportremove': ('demo-report-removal', 'demo-report-remove'),
}


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def save_report(path, report):
    staged = path.with_suffix('.tmp')
    staged.write_text(json.dumps(report, indent=2) + '\n')
    staged.replace(path)


def prepare(args, root):
    candidate = root / 'candidate'
    candidate.mkdir()
    archive, save = args.archive.resolve(), args.save.resolve()
    with ZipFile(archive) as bundle:
        mod_info = next(name for name in bundle.namelist() if name.count('/') == 1 and name.endswith('/info.json'))
        info = json.loads(bundle.read(mod_info))
        assert info['name'] == 'fabric-ui-playground', 'Expected the Fabric mod archive'
    shutil.copy2(archive, candidate / 'fabric.zip')
    shutil.copy2(save, candidate / 'demo.zip')
    shutil.copy2(Path(__file__), root / 'demo-driver.py')
    shutil.copytree(SOURCE / 'tests/test-driver', candidate / 'driver')
    shutil.copy2(SOURCE / 'tests/demo-campaign/control.lua', candidate / 'driver/control.lua')
    subprocess.run([sys.executable, str(SOURCE / 'prepare-mods.py'), str(candidate)], check=True, timeout=30)
    required = candidate / 'mods/mod-list.json'
    data = json.loads(required.read_text())
    data['mods'].append({'name': 'fabric-ui-test-driver', 'enabled': True})
    required.write_text(json.dumps(data))
    shutil.copytree(candidate / 'driver', candidate / 'mods/fabric-ui-test-driver')
    shutil.rmtree(candidate / 'driver')
    (candidate / 'workflows').mkdir()
    for workflow, (scenario, _) in EXTRA_WORKFLOWS.items():
        shutil.copy2(SOURCE / 'tests' / scenario / 'control.lua', candidate / 'workflows' / (workflow + '.lua'))
    name = '{}_{}.zip'.format(info['name'], info['version'])
    shutil.move(candidate / 'fabric.zip', candidate / 'mods' / name)
    return candidate, info, name


def snapshot(candidate):
    return {p.relative_to(candidate).as_posix(): sha(p)
            for p in sorted(candidate.rglob('*')) if p.is_file()}


def case_run(executable, candidate, root, case, timeout):
    case_dir = root / case['id']
    case_dir.mkdir()
    shutil.copy2(candidate / 'demo.zip', case_dir / 'scratch.zip')
    shutil.copytree(candidate / 'mods', case_dir / 'mods')
    (case_dir / 'config.ini').write_text('[path]\nread-data=__PATH__system-read-data__\nwrite-data=' + str(case_dir) + '\n')
    workflow = case['workflow']
    parameter = 'demo-campaign:{}:{}'.format(workflow, case['seed'])
    if workflow in EXTRA_WORKFLOWS:
        shutil.copy2(candidate / 'workflows' / (workflow + '.lua'), case_dir / 'mods/fabric-ui-test-driver/control.lua')
        parameter = EXTRA_WORKFLOWS[workflow][1]
    launch = [
        str(executable), '--config', str(case_dir / 'config.ini'), '--mod-directory', str(case_dir / 'mods'),
        '--test-save', str(case_dir / 'scratch.zip'), '--test-arg', parameter, '--test-ticks',
        '7200' if workflow in {'slotapply', 'slotcycle', 'slots2', 'provider', 'reportremove'} else '1200',
    ]
    log_path = case_dir / 'engine.log'
    result = dict(case, passed=False, observations=0)
    with log_path.open('w') as log:
        try:
            finished = subprocess.run(launch, timeout=timeout, stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
            result['exit_code'] = finished.returncode
        except subprocess.TimeoutExpired:
            result['error'] = 'Factorio exceeded the per-profile wall-clock limit'
    text = log_path.read_text()
    is_slot = workflow in {'recovery', 'slotapply', 'slotcycle', 'slots2'}
    trace_name = 'demo-slot-observations.jsonl' if is_slot else 'demo-campaign-observations.jsonl'
    trace = case_dir / 'script-output' / trace_name
    records = [json.loads(line) for line in trace.read_text().splitlines()] if trace.is_file() else []
    result['observations'] = len(records)
    result['last_observed_action'] = records[-1] if records else None
    marker = 'DEMO_SLOT_RECOVERY_PASS' if is_slot else 'DEMO_CAMPAIGN_PASS'
    result['passed'] = result.get('exit_code') == 0 and marker in text and 'Test passed at tick ' in text and len(records) >= 3
    if workflow == 'remove' and 'it has a connection outside this change' not in text:
        result['passed'] = False
        result['error'] = 'Engine did not report the expected removal rejection'
    if not result['passed'] and 'error' not in result:
        result['error'] = next((line.strip() for line in text.splitlines() if line.startswith('__fabric-ui-test-driver__/control.lua:')),
                               'Engine did not report passing completion')
    result['trace'] = trace.relative_to(root).as_posix() if trace.is_file() else None
    result['log'] = log_path.relative_to(root).as_posix()
    return result


def run(args):
    executable = args.factorio.resolve()
    help_text = subprocess.check_output([str(executable), '--help'], text=True, timeout=15)
    if 'load the specified scenario headless' not in help_text or '--test-save' not in help_text:
        raise RuntimeError('Executable does not support headless save tests')
    if args.output:
        root = args.output.resolve()
        root.mkdir(parents=True)
    else:
        root = Path(tempfile.mkdtemp(prefix='fabric-demo-campaign-'))
    print('Campaign artifacts: ' + str(root), flush=True)
    original_save_sha = sha(args.save.resolve()) if args.save else None
    original_archive_sha = sha(args.archive.resolve()) if args.archive else None
    if args.replay:
        source = args.replay.resolve()
        manifest = json.loads(source.read_text())
        if manifest['engine_sha256'] != sha(executable) or manifest['runner_sha256'] != sha(Path(__file__)):
            raise RuntimeError('Replay requires the original engine and frozen campaign driver')
        expected = source.parent / 'candidate'
        if snapshot(expected) != manifest['inputs_sha256']:
            raise RuntimeError('Replay inputs are different from the manifest')
        candidate = root / 'candidate'
        shutil.copytree(expected, candidate)
        shutil.copy2(Path(__file__), root / 'demo-driver.py')
        if args.case:
            manifest['cases'] = [case for case in manifest['cases'] if case['id'] == args.case]
        if not manifest['cases']:
            raise RuntimeError('No matching cases')
        manifest['replay_of'] = str(source)
    else:
        candidate, info, mod_zip = prepare(args, root)
        cases = []
        for index in range(args.cases):
            seed = int.from_bytes(hashlib.sha256('{}:{}'.format(args.seed, index).encode()).digest()[:4], 'big')
            workflow = args.workflow or WORKFLOWS[index % len(WORKFLOWS)]
            cases.append({'id': 'case-{:04d}'.format(index + 1), 'seed': seed, 'workflow': workflow})
        manifest = {'engine_sha256': sha(executable), 'runner_sha256': sha(Path(__file__)),
            'mod_version': info['version'], 'archive_name': mod_zip, 'source_archive_sha256': original_archive_sha,
            'source_save_sha256': original_save_sha, 'cases': cases, 'inputs_sha256': snapshot(candidate)}
    save_report(root / 'manifest.json', manifest)
    results = {'passed': False, 'cases': []}
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        active = [pool.submit(case_run, executable, candidate, root, case, args.timeout) for case in manifest['cases']]
        for task in as_completed(active):
            result = task.result()
            results['cases'].append(result)
            results['cases'].sort(key=lambda c: c['id'])
            save_report(root / 'results.json', results)
            print('{} {} seed {}: {} ({} observations)'.format(result['id'], result['workflow'],
                result['seed'], 'passed' if result['passed'] else 'failed', result['observations']), flush=True)
    if args.save and sha(args.save.resolve()) != original_save_sha:
        raise RuntimeError('Supplied save changed during campaign')
    if args.archive and sha(args.archive.resolve()) != original_archive_sha:
        raise RuntimeError('Supplied archive changed during campaign')
    results['total_checked_actions'] = sum(case['observations'] for case in results['cases'] if case['passed'])
    results['passed'] = all(case['passed'] for case in results['cases'])
    save_report(root / 'results.json', results)
    return results['passed']


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--factorio', required=True, type=Path)
    parser.add_argument('--archive', type=Path)
    parser.add_argument('--save', type=Path)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--replay', type=Path)
    parser.add_argument('--case')
    parser.add_argument('--cases', type=int, default=104)
    parser.add_argument('--workers', type=int, default=3)
    parser.add_argument('--workflow', choices=WORKFLOWS + tuple(EXTRA_WORKFLOWS))
    parser.add_argument('--seed', type=int, default=20261120)
    parser.add_argument('--timeout', type=int, default=120)
    args = parser.parse_args()
    if not args.replay and not (args.archive and args.save):
        parser.error('A new campaign requires --archive and --save')
    if args.case and not args.replay:
        parser.error('--case requires --replay')
    if min(args.cases, args.workers, args.timeout) < 1:
        parser.error('--cases, --workers and --timeout must be positive')
    return args


if __name__ == '__main__':
    sys.exit(0 if run(arguments()) else 1)
