#!/usr/bin/env python3
"""Prepare unscored native-device stations from the exact report save."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import time
import zipfile

sys.dont_write_bytecode = True
from prepare_bays import digest, send

HERE = Path(__file__).resolve().parent
PREP = 'fabric-native-fixture-prep'


def canonical_groups(plan_path, selected):
    plan = json.loads(plan_path.read_text())
    groups = {}
    for row in plan['cases']:
        if row['family'] == 'native-entities':
            groups.setdefault(row['target'], []).append(row)
    if len(groups) != 20 or any(len(rows) != 6 for rows in groups.values()):
        raise ValueError('Expected the canonical 20 prototypes and six actions apiece')
    missing = set(selected) - set(groups)
    if missing:
        raise ValueError('Unknown canonical prototypes ' + ', '.join(sorted(missing)))
    return {name: groups[name] for name in (selected or groups)}


def output_message(log, marker):
    for line in reversed(log.splitlines()):
        if marker + ' {' in line and line.endswith('}'):
            return json.loads(line.rpartition(marker + ' ')[2])


def start(factorio, profile, mods, settings, source, save_name, wait, prepare_command=None, audit_command=None):
    profile.mkdir()
    (profile / 'saves').mkdir()
    seed = profile / 'seed.zip'
    shutil.copy2(source, seed)
    config = profile / 'config.ini'
    config.write_text(f'[path]\nread-data=__PATH__system-read-data__\nwrite-data={profile}\n')
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    command = [str(factorio), '--config', str(config), '--mod-directory', str(mods), '--server-settings', str(settings),
               '--bind', '127.0.0.1', '--port', str(port), '--start-server', str(seed)]
    log = profile / 'engine.log'
    saved = profile / 'saves' / (save_name + '.zip')
    with log.open('w') as stream:
        process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=stream, stderr=subprocess.STDOUT, text=True)
        try:
            started = time.monotonic()
            last = 0
            checked = None
            phase = 'load'
            while time.monotonic() - started < wait and process.poll() is None:
                if phase == 'saved' and zipfile.is_zipfile(saved):
                    return saved, checked
                observed = log.read_text()
                if 'NATIVE_PREP_ERROR {' in observed:
                    error = output_message(observed, 'NATIVE_PREP_ERROR')
                    if error:
                        raise RuntimeError(error['error'])
                if phase == 'load' and 'to(InGame)' in observed:
                    if prepare_command:
                        send(process, prepare_command)
                        phase = 'prepare'
                        last = time.monotonic()
                    elif audit_command:
                        send(process, audit_command)
                        phase = 'audit'
                        last = time.monotonic()
                    else:
                        send(process, '/server-save ' + save_name)
                        phase = 'saved'
                elif phase == 'prepare':
                    if 'NATIVE_PREP_LAYOUT {' in observed:
                        phase = 'verify'
                    elif time.monotonic() - last >= 2:
                        send(process, prepare_command)
                        last = time.monotonic()
                elif phase == 'verify':
                    checked = output_message(observed, 'NATIVE_PREP_CHECK')
                    if checked and checked.get('ready'):
                        send(process, '/server-save ' + save_name)
                        phase = 'saved'
                    elif time.monotonic() - last >= 1:
                        send(process, f"/c local ok,value=pcall(remote.call,'{PREP}','finish'); "
                             "if ok then log('NATIVE_PREP_CHECK '..helpers.table_to_json(value)) "
                             "else log('NATIVE_PREP_ERROR '..helpers.table_to_json{error=tostring(value)}) end")
                        last = time.monotonic()
                elif phase == 'audit':
                    checked = output_message(observed, 'NATIVE_CLEAN_OK')
                    if checked:
                        send(process, '/server-save ' + save_name)
                        phase = 'saved'
                    elif time.monotonic() - last >= 2:
                        send(process, audit_command)
                        last = time.monotonic()
                time.sleep(.15)
            raise RuntimeError(f'Headless fixture did not finish. Inspect {log}')
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


def audit_stations(observed):
    sites = [{key: row[key] for key in ('action', 'state', 'position', 'direction', 'neighbor', 'target') if key in row}
             for row in observed['plan']['stations']]
    plan = json.dumps({'prototype': observed['plan']['prototype'], 'sites': sites}, separators=(',', ':'))
    return (
        f"/c local ok,err=pcall(function() local plan=helpers.json_to_table([==[{plan}]==]); "
        f"assert(not remote.interfaces['{PREP}'],'Fixture cleanup retained the setup helper'); "
        "local p=game.get_player(1); local w=game.surfaces.nauvis; "
        "local function find(s) for _,e in ipairs(w.find_entities_filtered{name=s.name,position=s.position,radius=0.05,force=p.force}) "
        "do if e.unit_number==s.unit then return e end end end; "
        "for _,s in ipairs(plan.sites) do assert(find(s.neighbor),'Saved neighboring body changed: '..s.action); "
        "if s.target then local e=assert(find(s.target),'Saved exact target changed: '..s.action); "
        "assert(e.to_be_deconstructed()==(s.state=='marked'),'Saved deconstruction state changed: '..s.action); "
        "if s.state=='ghost' then assert(e.ghost_name==plan.prototype,'Saved ghost prototype changed') end "
        "else assert(w.can_place_entity{name=plan.prototype,position=s.position,direction=s.direction,force=p.force,"
        "build_check_type=defines.build_check_type.manual},'Saved empty footprint changed: '..s.action) end end end); "
        "if ok then log('NATIVE_CLEAN_OK '..helpers.table_to_json{verified=true}) "
        "else log('NATIVE_PREP_ERROR '..helpers.table_to_json{error=tostring(err)}) end"
    )


def prepare_one(args, production, temporary, settings, item):
    prototype, rows = item
    quoted = json.dumps(prototype)
    command = (f"/c local ok,value=pcall(remote.call,'{PREP}','prepare',{quoted}); "
               "if ok then log('NATIVE_PREP_LAYOUT '..helpers.table_to_json(value)) "
               "else log('NATIVE_PREP_ERROR '..helpers.table_to_json{error=tostring(value)}) end")
    try:
        staged, observed = start(args.factorio, args.output / (prototype + '-prep'), temporary, settings,
                                 args.save, prototype, args.timeout, command)
        cleaned, _ = start(args.factorio, args.output / (prototype + '-clean'), production, settings,
                           staged, prototype, args.timeout, audit_command=audit_stations(observed))
        kept = args.output / 'saves' / (prototype + '.zip')
        shutil.copy2(cleaned, kept)
        with zipfile.ZipFile(kept) as archive:
            list_file = next((name for name in archive.namelist() if name.endswith('/mod-list.json')), None)
            if list_file:
                assert PREP not in archive.read(list_file).decode(), 'Temporary prep mod leaked into the fixture'
        specs = {row['action']: row['case_id'] for row in rows}
        for station in observed['plan']['stations']:
            station['case_id'] = specs[station['action']]
        return {'family': 'native-entities', 'setup': rows[0]['setup'], 'sha256': digest(kept),
                'save': str(kept.relative_to(args.output)), 'observed': observed}, None
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        return None, {'prototype': prototype, 'cases': [row['case_id'] for row in rows], 'reason': str(error)}


def run(args):
    groups = canonical_groups(args.plan, args.prototype)
    args.output.mkdir(parents=True)
    (args.output / 'saves').mkdir()
    subprocess.run([sys.executable, str(HERE.parent / 'prepare-mods.py'), str(args.output)], check=True, timeout=30)
    production = args.output / 'mods'
    shutil.copy2(args.archive, production / args.archive.name)
    temporary = args.output / 'prep-mods'
    shutil.copytree(production, temporary)
    meta = temporary / 'mod-list.json'
    entries = json.loads(meta.read_text())
    entries['mods'].append({'name': PREP, 'enabled': True})
    meta.write_text(json.dumps(entries))
    mod = temporary / PREP
    mod.mkdir()
    (mod / 'info.json').write_text(json.dumps({'name': PREP, 'version': '0.1.0', 'title': 'Disposable native fixture prep',
                                               'author': 'Fabric QA', 'factorio_version': '2.1', 'dependencies': ['base', 'fabric-ui-playground']}))
    shutil.copy2(HERE / 'native_fixture.lua', mod / 'control.lua')
    example = next(path / 'data/server-settings.example.json' for path in args.factorio.parents
                   if (path / 'data/server-settings.example.json').is_file())
    server = json.loads(example.read_text())
    server.update(name='Fabric native QA checkpoint', visibility={'public': False, 'lan': False},
                  require_user_verification=False, auto_pause=False, autosave_interval=0)
    settings = args.output / 'server-settings.json'
    settings.write_text(json.dumps(server))
    result = {'source_save_sha256': digest(args.save), 'archive_sha256': digest(args.archive),
              'plan_sha256': digest(args.plan), 'fixtures': [], 'blocked': []}
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        for fixture, error in pool.map(lambda row: prepare_one(args, production, temporary, settings, row), groups.items()):
            if fixture:
                result['fixtures'].append(fixture)
                print(fixture['save'], flush=True)
            else:
                result['blocked'].append(error)
                print(error['reason'], file=sys.stderr, flush=True)
    (args.output / 'fixtures.json').write_text(json.dumps(result, indent=2) + '\n')
    return int(bool(result['blocked']))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ('factorio', 'archive', 'save', 'plan', 'output'):
        parser.add_argument('--' + key, required=True, type=lambda path: Path(path).expanduser().resolve())
    parser.add_argument('--prototype', action='append', default=[], help='Prepare only representative prototypes')
    parser.add_argument('--workers', type=int, default=3)
    parser.add_argument('--timeout', type=float, default=65)
    args = parser.parse_args()
    if args.workers < 1 or args.timeout <= 0:
        parser.error('Workers and timeout must be positive')
    sys.exit(run(args))
