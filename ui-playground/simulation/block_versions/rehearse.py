#!/usr/bin/env python3
"""Open a pinned legacy save in a private paused profile and compare shadow evidence."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import shutil
import socket
import subprocess
import time
from zipfile import ZipFile

from shadow import convert


SOURCE_SHA = '8618ed81be08b926041b887eec9cb22bf26bb1587d965ff6c8d9bd6809fc95d3'
LEGACY = 'block-versions_0.4.23'
DEPENDENCIES = (
    '0-things_0.6.7', 'GhostScanner4IgnoreAssigned_4.4.0', 'cybersyn_2.1.2',
    'cybersyn2_0.5.1', 'flib_0.17.2', 'mineore_2.1.3',
)


def digest(path):
    with path.open('rb') as stream:
        result = sha256()
        for block in iter(lambda: stream.read(1 << 20), b''):
            result.update(block)
    return result.hexdigest()


def export_mods(source, profile):
    mods = profile / 'mods'
    mods.mkdir()
    archives = {}
    for name in DEPENDENCIES + (LEGACY,):
        original = source / (name + '.zip')
        archives[name] = digest(original)
        if name != LEGACY:
            shutil.copy2(original, mods / original.name)
            continue
        replacement = Path(__file__).with_name('reader.lua').read_bytes()
        with ZipFile(original) as old, ZipFile(mods / original.name, 'w') as new:
            for member in old.infolist():
                data = replacement if member.filename == f'{LEGACY}/control.lua' else old.read(member)
                new.writestr(member, data)
        archives['legacy_reader'] = digest(mods / original.name)
    startup_settings = source / 'mod-settings.dat'
    if startup_settings.is_file():
        shutil.copy2(startup_settings, mods / startup_settings.name)
        archives[startup_settings.name] = digest(startup_settings)
    names = [name.rsplit('_', 1)[0] for name in DEPENDENCIES + (LEGACY,)]
    names += ['base', 'elevated-rails', 'quality', 'space-age', 'recycler']
    (mods / 'mod-list.json').write_text(json.dumps({'mods': [{'name': n, 'enabled': True} for n in names]}))
    return mods, archives


def wait_until(process, log, predicate, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return
        if process.poll() is not None:
            break
        time.sleep(.15)
    raise RuntimeError(f'Scratch engine did not complete the requested step. See {log}.')


def send(process, command):
    process.stdin.write(command + '\n')
    process.stdin.flush()


def read_entries(path):
    with path.open() as source:
        return [json.loads(line) for line in source]


def compare_capture(before, after):
    first, second = read_entries(before), read_entries(after)
    if first != second:
        raise RuntimeError(f'Unchanged-world comparison failed for {before.name}')
    return {'before_sha256': digest(before), 'after_sha256': digest(after), 'rows': len(first)}


def run(args):
    source_before = digest(args.save)
    if source_before != args.source_sha256:
        raise ValueError('The source save has a different SHA-256')
    args.output.mkdir(parents=True, exist_ok=False)
    frozen = args.output / 'source-copy.zip'
    shutil.copy2(args.save, frozen)
    assert digest(frozen) == source_before
    profile = args.output / 'profile'
    profile.mkdir()
    work = profile / 'loaded-copy.zip'
    shutil.copy2(frozen, work)
    assert digest(work) == source_before
    mods, archives = export_mods(args.mods, profile)
    config = profile / 'config.ini'
    config.write_text(f'[path]\nread-data=__PATH__system-read-data__\nwrite-data={profile}\n')
    settings = profile / 'server-settings.json'
    example = next(parent / 'data/server-settings.example.json' for parent in args.factorio.parents
                   if (parent / 'data/server-settings.example.json').is_file())
    server = json.loads(example.read_text())
    server.update(name='Disposable Block Versions shadow export',
                  visibility={'public': False, 'lan': False}, require_user_verification=False,
                  autosave_interval=0, auto_pause=True, allow_commands='admins-only')
    settings.write_text(json.dumps(server))
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as bind:
        bind.bind(('127.0.0.1', 0))
        port = bind.getsockname()[1]
    command = [str(args.factorio), '--config', str(config), '--mod-directory', str(mods),
               '--server-settings', str(settings), '--bind', '127.0.0.1', '--port', str(port),
               '--start-server', str(work)]
    log = profile / 'engine.log'
    exported = profile / 'script-output'
    with log.open('w') as engine_log:
        process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=engine_log,
                                   stderr=subprocess.STDOUT, text=True)
        try:
            wait_until(process, log, lambda: 'to(InGame)' in log.read_text(), args.timeout)
            send(process, '/bv-rehearse')
            done = exported / 'ready.txt'
            wait_until(process, log, done.is_file, args.timeout)
            captures = {label: compare_capture(exported / f'before-{label}.jsonl',
                                               exported / f'after-{label}.jsonl')
                        for label in ('world', 'cooperative')}
            loaded_before_shutdown = digest(work)
            if loaded_before_shutdown != source_before:
                raise RuntimeError('The private working save changed during the capture')
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=12)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
    if any(digest(save) != source_before for save in (args.save, frozen)):
        raise RuntimeError('The source or its frozen copy changed')
    source_tick = int(done.read_text())
    shadow = convert(exported)
    if shadow['source_tick'] != source_tick:
        raise RuntimeError('The export did not use the world comparison tick')
    path = args.output / 'fabric-shadow.json'
    with path.open('w') as target:
        json.dump(shadow, target, indent=2, sort_keys=True)
        target.write('\n')
    report = {'archive_inputs': archives, 'source_save_sha256': source_before,
              'source_save_unchanged': True, 'frozen_copy_unchanged': True,
              'loaded_copy_before_shutdown_sha256': loaded_before_shutdown,
              'loaded_copy_after_shutdown_sha256': digest(work),
              'before_tick': source_tick, 'after_tick': source_tick,
              'world_evidence': captures, 'legacy_sha256': digest(exported / 'legacy.jsonl'),
              'engine_shadow_probe_sha256': digest(exported / 'shadow-decode.jsonl'),
              'shadow_sha256': digest(path), 'summary': shadow['summary'],
              'limits': ['The reader disables Block Versions control callbacks in its private archive.',
                         'Same-tick equality covers the loaded world, after the engine opened the old save.',
                         'Factorio may rewrite the expendable working save during its normal shutdown.',
                         'The shadow is inert JSON. No production importer, ownership grant or cutover ran.']}
    (args.output / 'audit.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, indent=2))


def path(value):
    return Path(value).expanduser().resolve()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for field in ('factorio', 'save', 'mods', 'output'):
        parser.add_argument('--' + field, required=True, type=path)
    parser.add_argument('--source-sha256', default=SOURCE_SHA)
    parser.add_argument('--timeout', type=float, default=240)
    run(parser.parse_args())
