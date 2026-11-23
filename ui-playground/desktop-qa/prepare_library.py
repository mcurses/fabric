#!/usr/bin/env python3
"""Prepare a shared, unscored library checkpoint and camera-relative map witnesses."""

import argparse
import json
from pathlib import Path
import shutil
import sys
import zipfile

sys.dont_write_bytecode = True
from prepare_bays import digest
from prepare_native import start


HERE = Path(__file__).resolve().parent


def run(args):
    cases = json.loads(args.plan.read_text())['cases']
    library = [case for case in cases if case['family'] == 'template-library']
    if len(library) != 275:
        raise ValueError('Provide the verified 275-case desktop library family')
    args.output.mkdir(parents=True)
    production = args.output / 'mods'
    shutil.copytree(args.mods, production)
    for older in production.glob('fabric-ui-playground_*.zip'):
        older.unlink()
    if (production / 'fabric-ui-playground').exists():
        shutil.rmtree(production / 'fabric-ui-playground')
    shutil.copy2(args.archive, production / args.archive.name)
    temporary = args.output / 'prep-mods'
    shutil.copytree(production, temporary)
    (temporary / args.archive.name).unlink()
    with zipfile.ZipFile(args.archive) as archive:
        archive.extractall(temporary)
    control = temporary / args.archive.stem / 'control.lua'
    with control.open('a') as file:
        file.write('\n' + (HERE / 'library_fixture.lua').read_text())
    example = next(folder / 'data/server-settings.example.json' for folder in args.factorio.parents
                   if (folder / 'data/server-settings.example.json').is_file())
    server = json.loads(example.read_text())
    server.update(name='Fabric library QA checkpoint', visibility={'public':False,'lan':False},
                  require_user_verification=False, auto_pause=False, autosave_interval=0)
    settings = args.output / 'server-settings.json'
    settings.write_text(json.dumps(server))
    clear_bay = 'true' if args.clear_bay else 'false'
    prepare = (f"/c local ok,value=pcall(remote.call,'fabric-native-fixture-prep','prepare',{clear_bay}); "
               "if ok then log('NATIVE_PREP_LAYOUT '..helpers.table_to_json(value)) "
               "else log('NATIVE_PREP_ERROR '..helpers.table_to_json{error=tostring(value)}) end")
    staged, witness = start(args.factorio,args.output/'prepare',temporary,settings,args.save,
                            'library-prepared',args.timeout,prepare)
    audit = ("/c local ok,e=pcall(function() assert(not remote.interfaces['fabric-native-fixture-prep']); "
             "local c=remote.call('fabric-v1','catalog'); "
             "assert(c.build_mode=='instant' and #c.templates==19); "
             "assert(not remote.call('fabric-v1','construction_status').error); "
             "assert(game.get_player(1)).clear_console(); "
             "end); if ok then log('NATIVE_CLEAN_OK '..helpers.table_to_json{verified=true}) "
             "else log('NATIVE_PREP_ERROR '..helpers.table_to_json{error=tostring(e)}) end")
    cleaned, _ = start(args.factorio,args.output/'clean',production,settings,staged,'library',args.timeout,
                       audit_command=audit)
    final = args.output / 'library.zip'
    shutil.copy2(cleaned,final)
    templates = {row['template_id']:row for row in witness['rows']}
    missing = []
    for case in library:
        data = templates.get(case['setup']['template_id'])
        action = case['action']
        if not data or data['name'] != case['target']:
            missing.append({'case_id':case['case_id'],'reason':'missing exact library card'})
        elif action in {'review-draft','commit','discard','version-list'} and not data.get('lamp_offset'):
            missing.append({'case_id':case['case_id'],'reason':'no clear fixture lamp site in tested camera range'})
        elif action == 'underlay' and not data.get('underlay_offset'):
            missing.append({'case_id':case['case_id'],'reason':'no scoped underlay witness in tested camera range'})
    save_hash = digest(final)
    unique_setups = {json.dumps(case['setup'],sort_keys=True):case['setup'] for case in library}
    fixtures = [{'family':'template-library','setup':setup,'save':final.name,'sha256':save_hash}
                for _, setup in sorted(unique_setups.items())]
    report = {'save':final.name,'sha256':save_hash,'archive_sha256':digest(args.archive),
              'source_save_sha256':digest(args.save),'plan_sha256':digest(args.plan),
              'surface':witness['surface'],'templates':templates,'needs_calibration':missing,
              'recovery':witness['recovery'],'fixtures':fixtures}
    (args.output/'fixtures.json').write_text(json.dumps(report,indent=2)+'\n')
    print(f'{final} {report["sha256"]}; {len(missing)} witness sites need calibration')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ('factorio','archive','save','plan','output','mods'):
        parser.add_argument('--'+key,required=True,type=lambda value:Path(value).expanduser().resolve())
    parser.add_argument('--timeout',type=float,default=65)
    parser.add_argument('--clear-bay',action='store_true',help='Exercise replacement of the copied saved work before settling')
    run(parser.parse_args())
