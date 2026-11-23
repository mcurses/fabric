"""Convert a loss-aware legacy export into inert, versioned Fabric-shaped data."""

import base64
from collections import Counter, defaultdict
import json
import zlib


def entries(path):
    with path.open() as stream:
        return [json.loads(line) for line in stream]


def unpack(value):
    if isinstance(value, dict) and 'entries' in value:
        table = {unpack(row['key']): unpack(row['value']) for row in value['entries']}
        if table and set(table) == set(range(1, len(table) + 1)):
            return [table[index] for index in range(1, len(table) + 1)]
        return table
    return value


def ordered(value):
    return value if isinstance(value, list) else []


def mapping(value):
    return value if isinstance(value, dict) else {i: item for i, item in enumerate(value, 1)}


def blueprint(encode):
    if not isinstance(encode, str) or not encode.startswith('0'):
        raise ValueError('Expected a version-0 Factorio blueprint string')
    return json.loads(zlib.decompress(base64.b64decode(encode[1:], validate=True)))


def centered(snapshot, half):
    # Coordinate convention used by Fabric's legacy starter catalog. Wire IDs
    # and mod tags are preserved verbatim and never treated as runtime identity.
    snap_keys = {'snap-to-grid', 'absolute-snapping', 'position-relative-to-grid'}
    result = {key: value for key, value in snapshot.items() if key not in snap_keys}
    for key in ('entities', 'tiles'):
        if key in snapshot:
            result[key] = [
                {**record, 'position': {'x': record['position']['x'] - half,
                                        'y': record['position']['y'] - half}}
                for record in snapshot[key]
            ]
    return result


def count_connections(snapshot):
    return len(snapshot.get('wires', [])) + sum(len(e.get('wires', [])) for e in snapshot.get('entities', []))


def cooperative_edges(snapshot):
    edges = Counter()
    for entity in snapshot.get('entities', []):
        for graph, targets in entity.get('tags', {}).get('@e', {}).items():
            edges[graph] += len(targets)
    return dict(edges)


def convert(directory):
    raw = entries(directory / 'legacy.jsonl')
    first = raw[0]
    assert first['kind'] == 'manifest' and first['schema'] == 1
    assert first['mods']['block-versions'] == '0.4.23'
    before = entries(directory / 'before-world.jsonl')
    cooperative = entries(directory / 'before-cooperative.jsonl')
    probe = entries(directory / 'shadow-decode.jsonl')
    assert first['tick'] == before[0]['tick'] == cooperative[0]['tick'] == probe[0]['tick']
    decoded_in_engine = {(row['module'], row['version']): row for row in probe[1:]}
    modules = {row['key']: unpack(row['raw']) for row in raw if row['kind'] == 'module'}
    blocks = {row['key']: unpack(row['raw']) for row in raw if row['kind'] == 'block'}
    storage = unpack(next(row['raw'] for row in raw if row['kind'] == 'storage'))
    surface = {row['index']: row for row in first['surfaces']}
    present = storage.get('present', {})
    size = first['block_size']
    half = size / 2
    ids = {key: index for index, key in enumerate(sorted(modules), 1)}
    versions = defaultdict(dict)
    notes = []
    counts = Counter()
    for row in raw:
        if row['kind'] != 'version':
            continue
        key, number = row['key'], row['version']
        data = unpack(row['raw'])
        candidate = {'legacy_version': number, 'usable_in_legacy': data.get('ok'),
                     'source_blueprint': data.get('bp')}
        if data.get('bp'):
            try:
                decoded = blueprint(data['bp'])['blueprint']
                candidate['snapshot'] = centered(decoded, half)
                candidate['cooperative_edges'] = cooperative_edges(decoded)
                witness = decoded_in_engine[key, number]
                assert (witness['entities'], witness['tiles'], witness['connections']) == (
                    len(decoded.get('entities', [])), len(decoded.get('tiles', [])), count_connections(decoded))
                counts['decoded_versions'] += 1
                counts['blueprint_wire_records'] += count_connections(decoded)
                counts['blueprint_cooperative_edges'] += sum(candidate['cooperative_edges'].values())
                counts['tagged_blueprint_entities'] += sum(bool(e.get('tags')) for e in decoded.get('entities', []))
                counts['blueprints_with_tags'] += any(e.get('tags') for e in decoded.get('entities', []))
            except (KeyError, TypeError, ValueError, zlib.error) as error:
                notes.append({'code': 'blueprint_unreadable', 'module': key, 'version': number,
                              'error': str(error)})
        else:
            notes.append({'code': 'version_without_blueprint', 'module': key, 'version': number})
        versions[key][number] = (candidate, ordered(data.get('fp')))

    catalog = []
    for key in sorted(modules):
        m = modules[key]
        catalog.append({'id': ids[key], 'name': m.get('label', key), 'legacy_key': key,
            'source_version': m.get('latest'), 'is_origin': key == storage.get('base_key', 'The Grid'),
            'legacy_present': bool(present.get(key)), 'frozen': not bool(present.get(key)),
            'size': [size, size], 'slots': ordered(m.get('slots')), 'legacy_order': m.get('order'),
            'uses': ordered(m.get('uses')), 'versions': [out for out, _ in versions[key].values()]})

    entity_index = defaultdict(list)
    override_observations = []
    for row in before[1:]:
        for physical in row['player_entities']:
            name = physical.get('ghost_name') or physical['name']
            point = (row['index'], name, physical['x'], physical['y'], physical['direction'])
            entity_index[point].append(physical)
            if '#instance' in (physical.get('description') or ''):
                override_observations.append({'surface': row['name'], 'runtime_entity': physical['key'],
                                              'text': physical['description']})

    claims = defaultdict(list)
    cells = []
    for key in sorted(blocks):
        block = blocks[key]
        saved_surface = surface[block['surface']]
        origin = saved_surface.get('origin') or {'x': 0, 'y': 0}
        x, y = origin['x'] + size * block['bx'], origin['y'] + size * block['by']
        row = {'legacy_key': key, 'surface_index': block['surface'], 'surface': saved_surface['name'],
               'grid_index': [block['bx'], block['by']], 'center': [x + half, y + half],
               'bounds': [[x, y], [x + size, y + size]], 'legacy_dev_key': block.get('dev'),
               'legacy_instant': block.get('instant'), 'placements': [], 'unmatched_saved_refs': []}
        cells.append(row)
        refs = mapping(block.get('refs', {}))
        consumed = set()

        def place(module, version, dx, dy, identifier, level=1, parent=None, slot=None, saved=False):
            spec = {'legacy_placement': identifier, 'legacy_module': module, 'template_id': ids.get(module),
                    'version': version, 'offset': [dx, dy], 'source': 'saved' if saved else 'derived'}
            if parent is not None:
                spec['parent'] = parent
            if slot is not None:
                spec['legacy_slot'] = slot
                spec['legacy_slot_scope'] = 'cell'
                # The legacy donor defines the offset. A root's order can
                # mention the slot in the UI without owning its placement.
                hints = [root for root in block.get('mods', {}) if root in modules
                         and slot in ordered(modules[root].get('order'))]
                spec['slot_host_hints'] = hints
                notes.append({'code': 'hostless_legacy_slot', 'block': key, 'slot': slot,
                              'host_hints': hints, 'world_offset': [dx, dy]})
            row['placements'].append(spec)
            version_data = versions[module].get(version)
            if version_data is None:
                notes.append({'code': 'missing_placement_version', 'block': key,
                              'placement': identifier, 'version': version})
                return
            for piece in version_data[1]:
                claim = (block['surface'], piece['n'], x + dx + piece['x'], y + dy + piece['y'], piece['d'])
                claims[claim].append({'cell': key, 'placement': identifier, 'template_id': ids[module],
                                      'legacy_instance_settings': bool(piece.get('inst'))})
            # Exact 0.4.23 source expands up to this depth, including the terminal entry.
            if level > 4:
                return
            for index, use in enumerate(ordered(modules[module].get('uses')), 1):
                child = use['key']
                child_id = f'{identifier}/{index}'
                inherited = modules.get(child, {}).get('latest')
                if inherited is None:
                    notes.append({'code': 'unknown_nested_source', 'block': key, 'placement': child_id})
                    continue
                previous = refs.get(child_id)
                matched = bool(previous and previous['key'] == child)
                if matched:
                    consumed.add(child_id)
                place(child, previous['ver'] if matched else inherited, dx + use['dx'], dy + use['dy'],
                      child_id, level + 1, identifier, saved=matched)

        for module, version in sorted(mapping(block.get('mods', {})).items()):
            place(module, version, 0, 0, module, saved=True)
        for slot, spec in sorted(mapping(block.get('slots', {})).items()):
            place(spec['key'], spec['ver'], spec['dx'], spec['dy'], f'slot:{slot}', slot=slot, saved=True)
        row['unmatched_saved_refs'] = sorted(set(refs) - consumed)
        if row['unmatched_saved_refs']:
            notes.append({'code': 'unmatched_saved_refs', 'block': key, 'placements': row['unmatched_saved_refs']})

    shadow_claims = []
    for coordinate in sorted(claims):
        choices = entity_index[coordinate]
        parts = claims[coordinate]
        unique = len(choices) == 1
        classification = (
            'missing' if not choices else 'multiple_runtime_candidates' if not unique else
            'shared_legacy_claim' if len(parts) > 1 else 'legacy_geometry_match'
        )
        counts[classification] += 1
        counts['matched_bodies'] += unique and choices[0]['name'] != 'entity-ghost'
        counts['matched_ghosts'] += unique and choices[0]['name'] == 'entity-ghost'
        shadow_claims.append({'position': list(coordinate), 'legacy_claimants': parts,
            'physical_matches': [entity['key'] for entity in choices],
            'classification': classification, 'automatic_ownership_granted': False})

    live_cooperative = [row for row in cooperative[1:] if row.get('bp')]
    for row in live_cooperative:
        decoded = blueprint(row['bp'])['blueprint']
        counts['live_cooperative_blueprints'] += 1
        counts['live_cooperative_tagged_entities'] += sum(bool(e.get('tags')) for e in decoded.get('entities', []))
        counts['live_blueprint_wire_records'] += count_connections(decoded)
        counts['live_cooperative_edges'] += sum(cooperative_edges(decoded).values())
        counts['live_blueprints_with_tags'] += any(e.get('tags') for e in decoded.get('entities', []))

    diagnostics = next(row for row in raw if row['kind'] == 'diagnostics')
    counts.update({
        'modules': len(catalog), 'versions': sum(len(v) for v in versions.values()),
        'legacy_cells': len(cells), 'legacy_placements': sum(len(c['placements']) for c in cells),
        'legacy_dev_records': len(storage.get('dev', {}).get('cells', {})),
        'frozen_modules': sum(m['frozen'] for m in catalog),
        'modules_with_slots': sum(bool(m['slots']) for m in catalog),
        'modules_with_nested_uses': sum(bool(m['uses']) for m in catalog),
        'recognized_instance_settings': len(override_observations),
        'legacy_claim_locations': len(shadow_claims), 'diagnostics': len(notes),
        'opaque_legacy_records': len(diagnostics.get('opaque', []))})
    return {'schema': 1, 'state': 'offline-shadow', 'reconcile_enabled': False,
            'source_tick': first['tick'], 'source_mods': first['mods'], 'source_library': first.get('source_label'),
            'summary': dict(counts),
            'world_surfaces': [{'index': row['index'], 'name': row['name'], 'total_entities': row['total_entities'],
                                'player_entities': len(row['player_entities'])} for row in before[1:]],
            'surfaces': first['surfaces'], 'templates': catalog, 'cells': cells, 'ownership_evidence': shadow_claims,
            'local_settings_observations': override_observations, 'diagnostics': notes, 'source_export': 'profile/script-output/legacy.jsonl',
            'live_cooperative_capture': 'profile/script-output/before-cooperative.jsonl',
            'unsupported': [
                'Block Versions 0.4.23 claims geometry by name, position and direction. It has no durable ownership proof for these matches.',
                'Missing occupants may be intentional omissions or unfinished construction. No replacement work is authorized.',
                'The persisted version and nesting are retained, but Fabric has no importer for legacy override, order or dev-cell state.',
                'Block Versions slots belong to the cell. Fabric slots need a host; saved offsets are retained without inventing a host.',
                'Cooperative graph and unmanaged settings remain in the native blueprint and observational sidecars. No live wiring or Things restoration ran.',
                'Opaque engine handles are described in the export and retained intact by the hashed source save.',
                'This format is for rehearsal and inspection. No runtime workspace, managed ownership, or reconciliation was enabled.'
            ]}
