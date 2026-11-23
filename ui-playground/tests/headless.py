#!/usr/bin/env python3
"""Frozen, disposable Factorio test profile. No GUI/client fallback.
A tick-limit exit of zero is NOT success: every suite must emit its pass marker.
Logs and profiles are retained, including on failure. Only owned processes stop.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import time
import zipfile

SOURCE = Path(__file__).resolve().parents[1]
SUITES = {
    'queue': ('command-queue', 'unit', 'COMMAND_QUEUE_PASS'),
    'smoke': ('ui-smoke', 'unit', 'FUNCTIONAL_SMOKE_PASS'),
    'integration': ('ui-integration', None, 'UI_INTEGRATION_PASS'),
    'commands': ('ui-integration', 'commands', 'COMMAND_INTEGRATION_PASS'),
    'builder': ('builder-acceptance', 'builder', 'BUILDER_ACCEPTANCE_PASS'),
    'placement': ('placement-acceptance', 'builder', 'PLACEMENT_UPDATE_ACCEPTANCE_PASS'),
    'robot': ('robot-acceptance', 'robot-builder', 'ROBOT_ACCEPTANCE_PASS'),
    'attach': ('attach-acceptance', 'robot-attach', 'ROBOT_ATTACH_PASS'),
    'persistence': (None, 'persistence', 'SAVE_RELOAD_PASS'),
    'gui-row-stability': (None, 'gui-row-stability', 'GUI_ROW_STABILITY_PASS'),
}
RESTART_SUITES = {'builder', 'robot'}


def run_engine(root, name, command, marker, timeout, report):
    log_path = root / (name + '.log')
    result = {'name': name, 'command': command, 'pass': False}
    report['suites'].append(result)
    started = time.monotonic()
    with log_path.open('w') as output:
        # subprocess.run kills/waits for only this child on timeout.
        completed = subprocess.run(command, stdout=output, stderr=subprocess.STDOUT, timeout=timeout)
    result['seconds'] = round(time.monotonic() - started, 3)
    result['exit_code'] = completed.returncode
    log_text = log_path.read_text()
    result['pass_marker'] = marker in log_text
    result['engine_finished'] = 'Test passed at tick ' in log_text
    result['pass'] = completed.returncode == 0 and result['pass_marker'] and result['engine_finished']
    print(json.dumps(result), flush=True)
    if not result['pass']:
        raise RuntimeError(name + ' failed; inspect ' + str(log_path))


def run_server_until(command, root, name, ready, timeout, report):
    # Ask the OS for a local UDP port. Only the isolated server may bind here.
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    command += ['--bind', '127.0.0.1', '--port', str(port)]
    log_path = root / (name + '.log')
    result = {'name': name, 'command': command, 'pass': False}
    report['suites'].append(result)
    started = time.monotonic()
    with log_path.open('w') as output:
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT)
        try:
            while time.monotonic() - started < timeout:
                if process.poll() is not None:
                    raise RuntimeError(name + ' exited early; inspect ' + str(log_path))
                if ready():
                    result['pass'] = True
                    return
                time.sleep(0.1)
            raise RuntimeError(name + ' timed out; inspect ' + str(log_path))
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            result['seconds'] = round(time.monotonic() - started, 3)
            result['exit_code'] = process.returncode


def run_restart(exe, root, name, scenario, fixture, timeout, report):
    restart = root / (name + '-restart')
    restart.mkdir()
    (restart / 'saves').mkdir()
    config = restart / 'config.ini'
    config.write_text('[path]\nread-data=__PATH__system-read-data__\nwrite-data=' + str(restart) + '\n')
    mods = restart / 'mods'
    shutil.copytree(root / 'mods', mods)
    scenario_source = root / 'scenarios' / scenario / 'control.lua'
    shutil.copy2(scenario_source, mods / 'fabric-ui-test-driver/control.lua')

    settings = restart / 'server-settings.json'
    server_example = next((parent / 'data/server-settings.example.json' for parent in exe.parents
                           if (parent / 'data/server-settings.example.json').is_file()), None)
    if server_example is None:
        raise RuntimeError('Factorio data/server-settings.example.json was not found')
    parameters = json.loads(server_example.read_text())
    parameters.update(name='Fabric disposable restart test', description='Isolated Fabric restart test',
                      visibility={'public': False, 'lan': False}, require_user_verification=False,
                      auto_pause=False, autosave_interval=0)
    settings.write_text(json.dumps(parameters))

    seed = restart / 'seed.zip'
    shutil.copy2(fixture.expanduser().resolve(), seed)
    report[name + '_restart_seed_sha256'] = hashlib.sha256(seed.read_bytes()).hexdigest()
    engine = [str(exe), '--config', str(config), '--mod-directory', str(mods),
              '--server-settings', str(settings), '--start-server']
    checkpoint = restart / 'saves' / ('fabric-' + name + '-mid-job.zip')
    run_server_until(engine + [str(seed)], restart, name + '-checkpoint',
                     lambda: zipfile.is_zipfile(checkpoint), timeout, report)
    report[name + '_restart_checkpoint_sha256'] = hashlib.sha256(checkpoint.read_bytes()).hexdigest()
    # A graceful server stop can update the loaded save. Preserve the checkpoint.
    resume = restart / 'resume.zip'
    shutil.copy2(checkpoint, resume)
    marker = restart / 'script-output' / (name + '-restart-pass.txt')
    run_server_until(engine + [str(resume)], restart, name + '-resume',
                     lambda: marker.is_file() and marker.read_text() == SUITES[name][2],
                     timeout, report)


def run(args):
    if args.suite in {'persistence', 'gui-row-stability'} and not args.save:
        raise ValueError('--suite '+args.suite+' requires --save')
    if args.restart_fixture and args.suite not in RESTART_SUITES | {'all'}:
        raise ValueError('--restart-fixture requires --suite builder, --suite robot, or --suite all')
    for suite, seed in {'builder': args.builder_seed, 'robot': args.robot_seed}.items():
        if seed is not None:
            if args.suite not in {suite, 'all'} or args.restart_fixture:
                raise ValueError('--' + suite + '-seed requires that suite and no --restart-fixture')
            if not 0 <= seed <= 4294967295:
                raise ValueError('--' + suite + '-seed must be an unsigned 32-bit integer')
    exe = args.factorio.expanduser().resolve()
    help_text = subprocess.check_output([str(exe), '--help'], text=True, timeout=15)
    if 'load the specified scenario headless' not in help_text:
        raise RuntimeError('Executable does not advertise headless --test-scenario; refusing fallback')
    root = args.output.resolve() if args.output else Path(tempfile.mkdtemp(prefix='fabric-headless-'))
    if args.output:
        root.mkdir(parents=True, exist_ok=False)
    print('Artifacts: ' + str(root), flush=True)
    report = {'passed': False, 'headless': True, 'suites': [], 'profile': str(root)}
    try:
        names = [name for name in SUITES if name != 'gui-row-stability' and (name != 'persistence' or args.save)] if args.suite == 'all' else [args.suite]
        shutil.copy2(Path(__file__), root / 'runner.py')
        shutil.copytree(SOURCE / 'tests/unit', root / 'unit')
        report['engine'] = subprocess.check_output([str(exe), '--version'], text=True, timeout=15).strip()
        (root / 'mods').mkdir()
        shutil.copytree(args.mod_source, root / 'mods/fabric-ui-playground')
        shutil.copytree(SOURCE / 'tests/test-driver', root / 'mods/fabric-ui-test-driver')
        for scenario in sorted({SUITES[name][0] for name in names if SUITES[name][0]}):
            shutil.copytree(SOURCE / 'tests' / scenario, root / 'scenarios' / scenario)
        (root / 'config.ini').write_text('[path]\nread-data=__PATH__system-read-data__\nwrite-data=' + str(root) + '\n')
        if args.frozen_mods:
            frozen = args.frozen_mods.expanduser().resolve()
            shutil.copy2(frozen / 'mod-list.json', root / 'mods/mod-list.json')
            for dependency in sorted(frozen.glob('*.zip')):
                shutil.copy2(dependency, root / 'mods' / dependency.name)
        else:
            subprocess.run([os.sys.executable, str(SOURCE / 'prepare-mods.py'), str(root)], check=True, timeout=30)
        modlist = root / 'mods/mod-list.json'
        data = json.loads(modlist.read_text())
        data['mods'].append({'name': 'fabric-ui-test-driver', 'enabled': True})
        modlist.write_text(json.dumps(data, indent=2))
        report['inputs_sha256'] = {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
                                  for folder in ('mods', 'scenarios', 'unit') for p in sorted((root / folder).rglob('*')) if p.is_file()}
        report['runner_sha256'] = hashlib.sha256((root / 'runner.py').read_bytes()).hexdigest()
        report['unit_skipped'] = args.engine_only
        report['unit_passed'] = None if args.engine_only else True
        report['unit_suites'] = []
        with (root / 'unit.log').open('w') as output:
            for test in ([] if args.engine_only else sorted((root / 'unit').glob('*.lua'))):
                unit = subprocess.run([args.lua, str(test), str(root / 'mods/fabric-ui-playground')],
                                      stdout=output, stderr=subprocess.STDOUT, timeout=30)
                report['unit_suites'].append({'name': test.name, 'passed': unit.returncode == 0})
                report['unit_passed'] = report['unit_passed'] and unit.returncode == 0
        if not args.engine_only and not report['unit_passed']:
            raise RuntimeError('Module regressions failed; inspect ' + str(root / 'unit.log'))
        for name in names:
            scenario, testarg, marker = SUITES[name]
            engine = [str(exe), '--config', str(root / 'config.ini'), '--mod-directory', str(root / 'mods'),
                      '--test-ticks', str(args.ticks)]
            if name in {'persistence', 'gui-row-stability'}:
                save = args.save.expanduser().resolve()
                report['save_sha256'] = hashlib.sha256(save.read_bytes()).hexdigest()
                command = engine + ['--test-save', str(save)]
            else:
                command = engine + ['--test-scenario', scenario]
            if name == 'builder' and args.builder_seed is not None:
                testarg = 'builder:' + str(args.builder_seed)
                report['builder_seed'] = args.builder_seed
            if name == 'robot' and args.robot_seed is not None:
                testarg = 'robot-builder:' + str(args.robot_seed)
                report['robot_seed'] = args.robot_seed
            if testarg:
                command += ['--test-arg', testarg]
            run_engine(root, name, command, marker, args.timeout, report)
            if name in RESTART_SUITES and args.restart_fixture:
                run_restart(exe, root, name, scenario, args.restart_fixture, args.timeout, report)
        report['passed'] = True
    except Exception as error:
        report['error'] = str(error)
        raise
    finally:
        (root / 'results.json').write_text(json.dumps(report, indent=2) + '\n')

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--factorio', type=Path, required=True)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--save', type=Path)
    parser.add_argument('--restart-fixture', type=Path, help='Disposable seed save containing player 1 for the server restart tests')
    parser.add_argument('--mod-source', type=Path, default=SOURCE / 'mod')
    parser.add_argument('--frozen-mods', type=Path, help='Prepared dependency archives and mod-list.json from a frozen profile')
    parser.add_argument('--builder-seed', type=int, help='Deterministic Builder fixture variation')
    parser.add_argument('--robot-seed', type=int, help='Deterministic robot fixture variation')
    parser.add_argument('--lua', default='lua')
    parser.add_argument('--engine-only', action='store_true', help='Skip module gates for a historical engine reproduction')
    parser.add_argument('--suite', choices=['all', *SUITES], default='all')
    parser.add_argument('--ticks', type=int, default=1200)
    parser.add_argument('--timeout', type=int, default=600)
    run(parser.parse_args())
