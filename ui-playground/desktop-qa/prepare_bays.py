#!/usr/bin/env python3
"""Prepare disposable Bay spine checkpoints. Desktop test actions are separate."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import itertools
import json
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import time
import zipfile


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def send(process, command):
    if process.poll() is not None:
        raise RuntimeError('Factorio exited before the checkpoint was ready')
    process.stdin.write(command + '\n')
    process.stdin.flush()


def assignments_lua(values):
    return '{' + ','.join(f'[{index}]={value}' for index, value in enumerate(values, 1) if value) + '}'


def prepare(args, mods, settings, seed, state):
    name = 'bay-' + '-'.join(map(str, state))
    profile = args.output / name
    profile.mkdir()
    (profile / 'saves').mkdir()
    shutil.copy2(seed, profile / 'seed.zip')
    config = profile / 'config.ini'
    config.write_text(f'[path]\nread-data=__PATH__system-read-data__\nwrite-data={profile}\n')
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
        udp.bind(('127.0.0.1', 0))
        port = udp.getsockname()[1]
    command = [str(args.factorio), '--config', str(config), '--mod-directory', str(mods),
               '--server-settings', str(settings), '--bind', '127.0.0.1', '--port', str(port),
               '--start-server', str(profile / 'seed.zip')]
    log = profile / 'engine.log'
    saved = profile / 'saves' / (name + '.zip')
    request = 'desktop-fixture-' + name
    submit = ("local c=remote.call('fabric-v1','catalog'); local i=c.instances[1]; local host; "
              "for _,ref in ipairs(i.references) do if ref.template_id==3 then host=ref end end; "
              "assert(host,'Bay spine missing in fixture'); "
              f"local r=remote.call('fabric-v1','submit',1,'{request}',"
              f"{{action='slot_apply',cell_id=i.id,ref_id=host.id,assignments={assignments_lua(state)}}}); "
              "log('DESKTOP_FIXTURE_SUBMIT '..helpers.table_to_json(r))")
    check = (f"local r=remote.call('fabric-v1','status',1,'{request}'); "
             "log('DESKTOP_FIXTURE_STATUS '..helpers.table_to_json(r))")
    with log.open('w') as output:
        process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=output, stderr=subprocess.STDOUT, text=True)
        try:
            deadline = time.monotonic() + args.timeout
            phase = 'start'
            last_poll = 0
            while time.monotonic() < deadline and process.poll() is None:
                if phase == 'saved' and zipfile.is_zipfile(saved):
                    break
                observed = log.read_text()
                if phase == 'start' and 'to(InGame)' in observed:
                    send(process, '/c ' + submit)
                    phase = 'submit'
                    last_poll = time.monotonic()
                elif phase == 'submit' and 'DESKTOP_FIXTURE_SUBMIT {' in observed:
                    phase = 'poll'
                elif phase == 'submit' and time.monotonic() - last_poll >= 2:
                    # The first console script can ask for repetition on a new save.
                    send(process, '/c ' + submit)
                    last_poll = time.monotonic()
                elif phase == 'poll':
                    lines = [line.rsplit('DESKTOP_FIXTURE_STATUS ', 1)[1]
                             for line in observed.splitlines() if 'DESKTOP_FIXTURE_STATUS {' in line]
                    result = json.loads(lines[-1]) if lines and lines[-1].endswith('}') else {}
                    if result.get('status') == 'settled':
                        send(process, '/c assert(game.get_player(1)).clear_console()')
                        send(process, '/server-save ' + name)
                        phase = 'saved'
                    elif result.get('status') == 'failed':
                        raise RuntimeError(f'{name}: {result.get("error")}')
                    elif time.monotonic() - last_poll >= 1:
                        send(process, '/c ' + check)
                        last_poll = time.monotonic()
                time.sleep(0.15)
            else:
                raise RuntimeError(f'{name} did not save. See {log}')
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=12)
    return {'assignments': state, 'save': str(saved.relative_to(args.output)), 'sha256': digest(saved)}


def run(args):
    args.output.mkdir(parents=True)
    subprocess.run([sys.executable, str(Path(__file__).resolve().parents[1] / 'prepare-mods.py'), str(args.output)],
                   check=True, timeout=30)
    mods = args.output / 'mods'
    shutil.copy2(args.archive, mods / args.archive.name)
    example = next(path / 'data/server-settings.example.json' for path in args.factorio.parents
                   if (path / 'data/server-settings.example.json').is_file())
    server_settings = json.loads(example.read_text())
    server_settings.update(name='Fabric private checkpoint prep', visibility={'public': False, 'lan': False},
                           require_user_verification=False, auto_pause=False, autosave_interval=0)
    settings = args.output / 'server-settings.json'
    settings.write_text(json.dumps(server_settings))
    states = args.assignment or list(itertools.product((0, 6, 7), repeat=3))
    assert len({tuple(state) for state in states}) == len(states), 'Duplicate checkpoint states'
    fixtures = []
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        for fixture in pool.map(lambda state: prepare(args, mods, settings, args.save, state), states):
            fixtures.append(fixture)
            print(fixture['save'], flush=True)
    manifest = {'source_save_sha256': digest(args.save), 'archive_sha256': digest(args.archive), 'fixtures': fixtures}
    (args.output / 'fixtures.json').write_text(json.dumps(manifest, indent=2) + '\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--factorio', type=lambda value: Path(value).expanduser().resolve(), required=True)
    parser.add_argument('--archive', type=lambda value: Path(value).resolve(), required=True)
    parser.add_argument('--save', type=lambda value: Path(value).resolve(), required=True)
    parser.add_argument('--output', type=lambda value: Path(value).resolve(), required=True)
    parser.add_argument('--assignment', nargs=3, choices=(0, 6, 7), type=int, action='append')
    parser.add_argument('--workers', type=int, default=3)
    parser.add_argument('--timeout', type=float, default=75)
    run(parser.parse_args())
