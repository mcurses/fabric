#!/usr/bin/env python3
"""Generate isolated instance-placement starting saves on the same Nauvis copy."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import shutil
import subprocess
import sys
import zipfile

sys.dont_write_bytecode = True
from prepare_bays import digest
from prepare_native import start


HERE = Path(__file__).resolve().parent


def prepare(args, production, temporary, settings, seed, setup):
    template = setup['template_id']
    placed = setup['placed']
    mode = setup['build_mode']
    key = f'{template}-{mode}-{"placed" if placed else "empty"}'
    root = args.output / key
    root.mkdir()
    prepare = (f"/c local ok,v=pcall(remote.call,'fabric-native-fixture-prep','prepare',{template},"
               f"{str(placed).lower()},'{mode}'); "
               "if ok then log('NATIVE_PREP_LAYOUT '..helpers.table_to_json(v)) "
               "else log('NATIVE_PREP_ERROR '..helpers.table_to_json{error=tostring(v)}) end")
    staged, detail = start(args.factorio, root/'prepare', temporary, settings, seed, 'placement-prepared',
                           args.timeout, prepare)
    audit = ("/c local ok,e=pcall(function() assert(not remote.interfaces['fabric-native-fixture-prep']); "
             "local c=remote.call('fabric-v1','catalog'); "
             f"assert(c.build_mode=='{mode}'); local i=assert(c.instances[{detail['cell']}]); "
             f"assert(i.name=='Placement QA' and #i.references=={2 if placed else 1}); "
             + (f"assert(i.references[2].template_id=={template}); " if placed else '')
             + "local p=assert(game.get_player(1)); "
             + f"assert(p.physical_position.x=={detail['physical']['x']} and p.physical_position.y=={detail['physical']['y']}); "
             + "assert(p.gui.screen.fabric_ui_playground and p.gui.screen.fabric_ui_playground.visible); p.clear_console(); "
             + "end); if ok then log('NATIVE_CLEAN_OK '..helpers.table_to_json{verified=true}) "
               "else log('NATIVE_PREP_ERROR '..helpers.table_to_json{error=tostring(e)}) end")
    cleaned, _ = start(args.factorio, root/'clean', production, settings, staged, 'placement', args.timeout,
                       audit_command=audit)
    final = root / 'placement.zip'
    shutil.copy2(cleaned, final)
    return {'family': 'instance-placement', 'setup': setup, 'sha256': digest(final),
            'save': final.relative_to(args.output).as_posix(), 'world_layout': detail}


def run(args):
    origin = json.loads(args.settled_manifest.read_text())
    archive = digest(args.archive)
    source = digest(args.report)
    seed = args.settled_manifest.parent / origin['save']
    if archive != origin['archive_sha256'] or source != origin['source_save_sha256'] or digest(seed) != origin['sha256']:
        raise ValueError('The settled seed provenance does not match the pinned archive and exact report save')
    plan = json.loads(args.plan.read_text())
    selected = {json.dumps(row['setup'], sort_keys=True) for row in plan['cases']
                if row['family'] == 'instance-placement' and
                (not args.template or row['setup']['template_id'] in args.template)}
    args.output.mkdir(parents=True)
    subprocess.run([sys.executable, str(HERE.parent / 'prepare-mods.py'), str(args.output)], check=True, timeout=30)
    production = args.output / 'mods'
    shutil.copy2(args.archive, production / args.archive.name)
    temporary = args.output / 'prep-mods'
    shutil.copytree(production, temporary)
    (temporary / args.archive.name).unlink()
    with zipfile.ZipFile(args.archive) as bundle:
        bundle.extractall(temporary)
    with (temporary / args.archive.stem / 'control.lua').open('a') as control:
        control.write('\n' + (HERE / 'placement_fixture.lua').read_text())
    example = next(folder / 'data/server-settings.example.json' for folder in args.factorio.parents
                   if (folder / 'data/server-settings.example.json').is_file())
    settings = args.output / 'server-settings.json'
    server = json.loads(example.read_text())
    server.update(name='Fabric placement QA checkpoint', visibility={'public': False, 'lan': False},
                  require_user_verification=False, auto_pause=False, autosave_interval=0)
    settings.write_text(json.dumps(server))
    setups = [json.loads(value) for value in sorted(selected)]
    fixtures, blocked = [], []
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        pending = [(setup, pool.submit(prepare, args, production, temporary, settings, seed, setup)) for setup in setups]
        for setup, task in pending:
            try:
                row = task.result()
            except (OSError, RuntimeError, ValueError) as error:
                blocked.append({'setup':setup, 'reason':str(error)})
                print(f'{setup}: {error}', file=sys.stderr, flush=True)
            else:
                fixtures.append(row)
                print(row['save'], flush=True)
    report = {'archive_sha256': archive, 'source_save_sha256': source, 'settled_seed_sha256': origin['sha256'],
              'plan_sha256': digest(args.plan), 'fixtures': fixtures, 'blocked': blocked}
    (args.output/'fixtures.json').write_text(json.dumps(report, indent=2)+'\n')
    return int(bool(blocked))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ('factorio', 'archive', 'report', 'plan', 'output', 'settled-manifest'):
        parser.add_argument('--'+key, required=True, type=lambda value: Path(value).expanduser().resolve())
    parser.add_argument('--template', type=int, action='append')
    parser.add_argument('--timeout', type=float, default=85)
    parser.add_argument('--workers', type=int, default=4)
    sys.exit(run(parser.parse_args()))
