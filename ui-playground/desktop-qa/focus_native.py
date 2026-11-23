#!/usr/bin/env python3
"""Derive normal-character starts for native desktop cases from production-only fixtures."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
import json
from pathlib import Path
import shutil
import sys

from prepare_native import audit_stations, digest, start


def focus_command(station):
    payload = json.dumps(station, separators=(',', ':'))
    return f"/silent-command local s=helpers.json_to_table([==[{payload}]==]); " + '''
local ok,result=pcall(function()
  local p=assert(game.get_player(1))
  local w=assert(game.surfaces.nauvis)
  if p.controller_type==defines.controllers.remote then p.exit_remote_view() end
  assert(p.controller_type==defines.controllers.character,'The report has no normal character controller')
  p.cheat_mode=false
  p.opened=nil
  p.clear_cursor()
  p.clear_console()
  local target=s.position
  for _,enemy in ipairs(w.find_entities_filtered{position=target,radius=192,force='enemy'}) do enemy.destroy() end
  w.daytime=0
  w.freeze_daytime=true
  local function offset(x,y) return {x=target.x+x,y=target.y+y} end
  local function find(spec)
    for _,entity in ipairs(w.find_entities_filtered{name=spec.name,position=spec.position,radius=.05,force=p.force}) do
      if entity.unit_number==spec.unit then return entity end
    end
  end
  local field=s.stock and 'stock' or (s.robot_storage and 'robot_storage')
  if field then
    local spec=s[field]
    local chest=assert(find(spec),'The fixture chest is missing')
    local at=assert(w.find_non_colliding_position(chest.name,offset(-4,4),3,.5),'No accessible chest footprint')
    assert(chest.teleport(at),'Could not move the fixture chest into ordinary character reach')
    spec.position=chest.position
    if field=='robot_storage' then
      local port=assert(find(s.robot_port))
      assert(chest.logistic_network and port.logistic_network
        and chest.logistic_network.network_id==port.logistic_network.network_id,'The recovery chest left the robot network')
    end
  end
  local camera=assert(w.find_non_colliding_position('character',offset(-3,1),3,.5),'No safe character start')
  assert(p.teleport(camera,w),'Could not focus the normal character')
  p.zoom=.8
  local function distance(a,b) return ((a.x-b.x)^2+(a.y-b.y)^2)^.5 end
  assert(distance(p.position,target)<p.build_distance,'Fixture target is outside ordinary build reach')
  if field then assert(distance(p.position,s[field].position)<p.reach_distance,'Fixture chest is outside ordinary reach') end
  for _,element in pairs(p.gui.screen.children) do
    if element.name:find('^fabric_ui_playground') or element.name=='fabric_remove_confirm' or element.name=='fabric_template_picker' then
      element.destroy()
    end
  end
  return {verified=true,station=s,camera={position=p.position,zoom=p.zoom,surface=p.surface.name,
    build_distance=p.build_distance,reach_distance=p.reach_distance}}
end)
if ok then log('NATIVE_CLEAN_OK '..helpers.table_to_json(result))
else log('NATIVE_PREP_ERROR '..helpers.table_to_json{error=tostring(result)}) end
'''.replace('\n', ' ')


def reload_command(observed):
    standard = audit_stations(observed).replace('/c ', '/silent-command ', 1)
    camera = observed['camera']
    position = camera['position']
    standard = standard.replace(
        'local function find(s)',
        "assert(p.controller_type==defines.controllers.character and p.surface==w and not p.cheat_mode,"
        "'Reload lost its normal Nauvis character'); "
        f"assert(math.abs(p.position.x-{position['x']})<.01 and math.abs(p.position.y-{position['y']})<.01,"
        "'Reload moved the focused character'); local function find(s)",
    )
    station = observed['plan']['stations'][0]
    chest = station.get('stock') or station.get('robot_storage')
    if chest:
        payload = json.dumps(chest, separators=(',', ':'))
        expected_count = 12 if station.get('stock') else 0
        statement = (f'local chest=assert(find(helpers.json_to_table([==[{payload}]==])),\'Reload lost the exact fixture chest\'); '
                     f'assert(chest.get_inventory(defines.inventory.chest).get_item_count()=={expected_count},'
                     "'Reload changed fixture stock'); ")
        standard = standard.replace('for _,s in ipairs(plan.sites)', statement + 'for _,s in ipairs(plan.sites)')
    return standard


def checkpoint(args, case, row):
    base = (args.fixtures.parent / row['save']).resolve()
    station = next(value for value in row['observed']['plan']['stations'] if value['case_id'] == case['case_id'])
    name = case['case_id'].lower()
    mods, settings = args.fixtures.parent / 'mods', args.fixtures.parent / 'server-settings.json'
    if digest(base) != row['sha256']:
        raise ValueError(f'Base fixture hash changed for {case["case_id"]}')
    staged, proof = start(args.factorio, args.output / name, mods, settings, base, name, args.timeout,
                          audit_command=focus_command(station))
    observed = deepcopy(row['observed'])
    observed['plan']['stations'] = [proof['station']]
    observed['camera'] = proof['camera']
    _, checked = start(args.factorio, args.output / (name + '-reload'), mods, settings,
                       staged, name, args.timeout, audit_command=reload_command(observed))
    assert checked['verified']
    kept = args.output / 'saves' / (name + '.zip')
    shutil.copy2(staged, kept)
    return {'family': case['family'], 'setup': case['setup'], 'case_id': case['case_id'],
            'base_fixture_save_sha256': row['sha256'], 'sha256': digest(kept),
            'save': str(kept.relative_to(args.output)), 'observed': observed}


def run(args):
    base = json.loads(args.fixtures.read_text())
    plan = json.loads(args.plan.read_text())
    if digest(args.plan) != base['plan_sha256'] or digest(args.archive) != base['archive_sha256']:
        raise ValueError('Archive or canonical plan differs from the audited base fixture manifest')
    if digest(args.fixtures.parent / 'mods' / args.archive.name) != base['archive_sha256']:
        raise ValueError('The local fixture mod differs from the selected archive')
    native = {case['case_id']: case for case in plan['cases'] if case['family'] == 'native-entities'}
    if not (set(args.case or []) | set(args.skip_case)) <= set(native):
        raise ValueError('Select case IDs from the native family')
    rows = {row['observed']['plan']['prototype']: row for row in base['fixtures']}
    cases = [native[case_id] for case_id in (args.case or native) if case_id not in args.skip_case]
    selected = [(case, rows[case['target']]) for case in cases]
    (args.output / 'saves').mkdir(parents=True, exist_ok=False)
    result = {key: base[key] for key in ('source_save_sha256', 'archive_sha256', 'plan_sha256')}
    result.update(base_manifest_sha256=digest(args.fixtures), fixtures=[], blocked=[])

    def prepare(pair):
        case, row = pair
        try:
            return checkpoint(args, case, row), None
        except (OSError, RuntimeError, ValueError) as error:
            return None, {'case_id': case['case_id'], 'reason': str(error)}

    with ThreadPoolExecutor(max_workers=args.workers) as workers:
        for fixture, error in workers.map(prepare, selected):
            if fixture:
                result['fixtures'].append(fixture)
                print(fixture['case_id'], fixture['save'], flush=True)
            else:
                result['blocked'].append(error)
                print(error, file=sys.stderr, flush=True)
    (args.output / 'fixtures.json').write_text(json.dumps(result, indent=2) + '\n')
    return int(bool(result['blocked']))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ('factorio', 'archive', 'fixtures', 'plan', 'output'):
        parser.add_argument('--' + key, type=lambda value: Path(value).expanduser().resolve(), required=True)
    parser.add_argument('--case', action='append')
    parser.add_argument('--skip-case', action='append', default=[])
    parser.add_argument('--workers', type=int, default=4)
    parser.add_argument('--timeout', type=float, default=40)
    sys.exit(run(parser.parse_args()))
