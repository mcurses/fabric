#!/usr/bin/env python3
"""Exercise sandbox Instant Remove against the canonical 0.3.10 placement saves."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import shutil
import sys

HERE = Path(__file__).resolve().parent
PLAYGROUND = HERE.parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(PLAYGROUND / 'desktop-qa'))
from prepare_native import start

TEMPLATES = {2, 4, 9, 10, 11, 12, 13, 17, 18, 19, 20, 25}
PROTECTION = {
    'no-sandbox': 'requires native deconstruction',
    'pin-rail': 'requires native deconstruction',
    'foreign-rail': None,
    'stocked-port': 'its inventory still contains items',
    'occupied-track': 'cannot safely remove the rail',
    'stocked-chest': 'its inventory still contains items',
    'external-wire': 'supports retained train-stop',
    'scheduled-stop': ('a train is stopped or scheduled', 'its Cybersyn2 station has ongoing train work'),
    'foreign-rail-signal': 'supports retained rail-signal',
    'stocked-tank': 'it still contains fluid',
    'controller-override': None,
    'private-controller-wire': 'its private circuit children could not be verified',
    'controller-delivery': 'its Cybersyn2 station has ongoing deliveries',
}
FAULTS = ('partial', 'mine-false', 'late-block')


def replaced(text, sentinel, code):
    if text.count(sentinel) != 1:
        raise ValueError('The retirement fault injection point changed: ' + sentinel)
    return text.replace(sentinel, code + '\n' + sentinel)


def inject_faults(source):
    source = replaced(source, '  return result.data,true', """
  if query.type == 'deliveries' and storage.active_delivery_probe_node == query.node_id then
    result.data = {{from_id=query.node_id}}
  end""")
    source = replaced(source, '      local drops = stock.surface.spill_item_stack{', """
      local fault = storage.escrow_fault
      if fault and fault.kind ~= 'mine-false' and not fault.hit and stack.name == 'copper-cable'
        and stock.position.x == fault.position.x and stock.position.y == fault.position.y then
        local test_inventory = game.create_inventory(1)
        test_inventory[1].set_stack(stack)
        test_inventory[1].count = 11
        local ground = stock.surface.spill_item_stack{position=stock.position,
          stack=test_inventory[1],allow_belts=false,use_start_position_on_failure=true}
        local delivered = 0
        for _, drop in ipairs(ground) do delivered = delivered + drop.stack.count end
        assert(delivered == 11)
        test_inventory.destroy()
        stack.count = stack.count - delivered
        fault.hit = true
        error('TEST_EVIDENCE partial delivery')
      end""")
    source = replaced(source, "    if entry.action == 'recover' and M.salvage(entity) then", """
    local fault = storage.escrow_fault
    if fault and not fault.seeded and fault.target == entity then
      local chest = entity.get_inventory(defines.inventory.chest)
      assert(chest.insert{name='copper-cable',count=37} == 37)
      fault.seeded = true
    end""")
    return replaced(source, '      assert(entity.mine{inventory = inventory, force = false, raise_destroyed = true},', """
      if fault and fault.kind == 'mine-false' and not fault.hit and fault.target == entity then
        local source = assert(chest.find_item_stack('copper-cable'))
        assert(source.count == 37 and inventory[1].set_stack(source))
        inventory[1].count = 11
        source.count = 26
        fault.hit = true
        if entity.remove_unfiltered_items then
          fault.restore_filter = true
          entity.remove_unfiltered_items = false
        end
        error('TEST_EVIDENCE mine returned false after partial transfer')
      end""")


def install(root, fixtures, source, faults=False):
    shutil.copytree(fixtures / 'mods', root, ignore=shutil.ignore_patterns('fabric-ui-playground*'))
    mod = root / 'fabric-ui-playground'
    shutil.copytree(source, mod)
    with (mod / 'control.lua').open('a') as control:
        control.write('\n' + (HERE / 'probe.lua').read_text())
    if faults:
        module = mod / 'instant_retirement.lua'
        module.write_text(inject_faults(module.read_text()))


def audit(body):
    return (
        '/c local ok,v=pcall(function() ' + body + " end); "
        "if not ok then log('NATIVE_PREP_ERROR '..helpers.table_to_json{error=tostring(v)}) "
        "elseif v then log('NATIVE_CLEAN_OK '..helpers.table_to_json(v)) end"
    )


def run(args):
    manifest = json.loads(args.fixtures.read_text())
    fixtures = args.fixtures.parent
    args.output.mkdir(parents=True)
    settings = fixtures / 'server-settings.json'
    cases = {}
    for row in manifest['fixtures']:
        setup = row['setup']
        if setup['build_mode'] == 'instant' and setup['placed'] and setup['template_id'] in TEMPLATES:
            save = fixtures / row['save']
            if hashlib.sha256(save.read_bytes()).hexdigest() != row['sha256']:
                raise ValueError('Wrong starting save: ' + str(save))
            cases[setup['template_id']] = (save, row['world_layout']['reference'])
    if set(cases) != TEMPLATES:
        raise ValueError('The manifest does not contain the twelve Instant removal fixtures')
    mods = args.output / 'mods'
    install(mods, fixtures, args.mod_source)
    fault_mods = args.output / 'fault-mods'
    install(fault_mods, fixtures, args.mod_source, faults=True)

    def engine(name, source, command, installed=mods):
        return start(args.factorio, args.output / name, installed, settings, source, 'result', 60,
                     audit_command=audit(command))

    def remove(template):
        source, reference = cases[template]
        command = f"return remote.call('fabric-instant-removal-probe','poll',{reference})"
        save, result = engine(f'remove-{template}', source, command)
        _, reloaded = engine(f'reload-{template}', save, command)
        for observation in (result, reloaded):
            assert observation['removed'] and observation['closed'] and observation['next_open'], observation
            if template == 17:
                assert observation['rail_can_be_destroyed'] and not observation['rail_present'], observation
        return {'remove': template, 'reload': True}

    def protect(kind):
        source, reference = cases[10 if kind == 'stocked-chest' else 17]
        command = (
            f"remote.call('fabric-instant-negative','prepare','{kind}'); "
            f"local result=remote.call('fabric-instant-removal-probe','poll',{reference}); "
            "if result then result.negative=remote.call('fabric-instant-negative','check');return result end"
        )
        installed = fault_mods if kind == 'controller-delivery' else mods
        _, result = engine(kind, source, command, installed)
        expected = PROTECTION[kind]
        log = (args.output / kind / 'engine.log').read_text()
        assert result['negative']['valid'], result
        if expected:
            messages = expected if isinstance(expected, tuple) else (expected,)
            assert not result['removed'] and result['removed_rail_count'] == 0, result
            assert any(message in log for message in messages), result
        else:
            assert result['removed'] and result['next_open'], result
        if kind in ('occupied-track', 'scheduled-stop'):
            assert result['negative']['alive_train'], result
        if kind in ('external-wire', 'private-controller-wire'):
            assert result['negative']['wired'], result
        if kind == 'foreign-rail-signal':
            assert result['negative']['signal_alive'] and result['negative']['connected'], result
        if kind == 'stocked-chest':
            assert result['negative']['stock'] == 23, result
        if kind == 'stocked-port':
            assert result['negative']['robots'] == 2, result
        if kind == 'stocked-tank':
            assert result['negative']['fluid'] > 0, result
        if kind == 'controller-override':
            assert result['negative']['priority'] == 17, result
        return {'preserved': kind}

    def recover(kind):
        source, _ = cases[10]
        save, interrupted = engine(f'{kind}-interrupt', source,
            f"return remote.call('fabric-escrow-test','start','{kind}')", fault_mods)
        _, completed = engine(f'{kind}-resume', save,
            "return remote.call('fabric-escrow-test','finish')", fault_mods)
        assert interrupted['escrow'] == (11 if kind == 'mine-false' else 26), interrupted
        assert completed['delivered'] == 37, completed
        return {'recovery': kind, 'delivered': completed['delivered']}

    def roundtrip(fresh):
        source, _ = cases[17]
        if fresh:
            row = next(row for row in manifest['fixtures'] if row['setup'] ==
                       {'template_id': 17, 'placed': False, 'build_mode': 'instant'})
            source = fixtures / row['save']
            if hashlib.sha256(source.read_bytes()).hexdigest() != row['sha256']:
                raise ValueError('Wrong empty Fluid Provider starting save')
        label = 'fresh' if fresh else 'legacy'
        flag = 'true' if fresh else 'false'
        _, result = engine('roundtrip-' + label, source,
            "return remote.call('fabric-instant-roundtrip','poll'," + flag + ")")
        assert result['first_controller'] != result['controller'] and result['reference'], result
        return {'roundtrip': label, 'new_controller': result['controller']}

    work = [(remove, template) for template in sorted(cases)]
    work += [(protect, kind) for kind in PROTECTION]
    work += [(recover, kind) for kind in FAULTS]
    work += [(roundtrip, fresh) for fresh in (False, True)]
    with ThreadPoolExecutor(max_workers=args.workers) as workers:
        pending = [workers.submit(action, case) for action, case in work]
        for result in pending:
            print(json.dumps(result.result()), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for flag in ('factorio', 'fixtures', 'output'):
        parser.add_argument('--' + flag, type=lambda value: Path(value).expanduser().resolve(), required=True)
    parser.add_argument('--mod-source', default=PLAYGROUND / 'mod', type=Path)
    parser.add_argument('--workers', default=4, type=int)
    run(parser.parse_args())
