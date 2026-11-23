#!/usr/bin/env python3
"""Build a deterministic desktop acceptance list from a copied save inventory."""
import argparse
from collections import Counter
import hashlib
import itertools
import json
from pathlib import Path


def make_cases(inventory):
    templates = {row['id']: row for row in inventory['templates']}
    bays = {row['name']: row for row in templates.values()}
    host = bays['Bay spine']
    requester = bays['Bayspine Requester']['id']
    provider = bays['Bayspine Provider']['id']
    slots = tuple(range(1, len(host['slots']) + 1))
    choices = (0, requester, provider)
    assert slots == (1, 2, 3)
    assert all(set(slot['compatible']) == {requester, provider} for slot in host['slots'])
    cases = []

    def add(priority, family, action, target, setup, steps, checks):
        cases.append(dict(priority=priority, family=family, action=action, target=target,
                          setup=setup, steps=steps, checks=checks))

    def slot_case(state, slot, choice, action):
        prior = state[slot - 1]
        name = templates[choice]['name'] if choice else 'Empty'
        picker = [f'Open Bay spine Slot {slot}.']
        select = [f'Choose {name} in the picker.'] if choice else [f'Click the X for Slot {slot}.']
        modified = list(state)
        modified[slot - 1] = choice
        other = 'Other slots keep their displayed assignments.'
        if action == 'hover':
            steps = picker + [f'Hover {name}, then move the pointer to the search field.']
            checks = [
                'The hovered component is visibly previewed at the selected map slot.' if choice != prior
                else 'The current footprint stays visible and the hover does not add a second build order.',
                'The hover overlay clears on pointer leave. No slot is staged.', other,
            ]
        elif action == 'stage':
            steps = (picker if choice else []) + select
            checks = [f'Slot {slot} displays {name}. The picker closes.',
                      'Apply is offered for a change. Physical work remains at its previous state.', other]
            if choice == prior:
                checks[1] = 'Selecting the already-applied choice leaves no additional staged change.'
        elif action == 'cancel':
            steps = (picker if choice else []) + select + ['Close Edit Instance, then reopen it.']
            checks = ['The staged value is discarded. The three applied assignments are restored.',
                      'The old overlay clears. Reopening leaves the editor usable.']
        else:
            steps = (picker if choice else []) + select + ['Click Apply. Open the next slot picker.']
            checks = [f'Applied assignments are {modified}. The next slot picker opens promptly.',
                      'Factorio shows native orders or the resulting physical pieces at the changed slot.', other]
        priority = 8 + sum(value == provider for value in state) * 2 + sum(value != 0 for value in state)
        priority += {'apply': 0, 'hover': 2, 'stage': 6, 'cancel': 9}[action]
        if state == (requester, requester, 0) and slot == 3 and choice == requester and action == 'hover':
            priority = 0
        if state == (requester, 0, requester) and slot == 2 and choice == provider and action == 'apply':
            priority = 1
        add(priority, 'bay-slots', action, f'Slot {slot} / {name}',
            {'host_template': host['id'], 'assignments': state, 'slot': slot, 'choice': choice}, steps, checks)

    add(2, 'instance-removal', 'confirm', 'Bay spine',
        {'template_id': host['id'], 'assignments': [requester, 0, requester], 'construction': 'partial'},
        ['Open Edit Instance. Click the X for Bay spine. Click Remove in the confirmation.',
         'Open Add a Template while any native demolition marks remain.'],
        ['Confirm closes; Bay spine leaves the instance; The Grid remains.',
         'The Add a Template panel opens while native work continues.'])
    add(3, 'instance-removal', 'cancel', 'Bay spine',
        {'template_id': host['id'], 'assignments': [requester, 0, requester]},
        ['Click the X for Bay spine. Click Cancel.'],
        ['The dialog closes. Bay spine and all slot assignments stay present.'])
    add(4, 'instance-removal', 'close', 'Bay spine', {'template_id': host['id'], 'assignments': [0, 0, 0]},
        ['Click the X for Bay spine. Close its confirmation using the dialog title-bar X.'],
        ['The dialog closes. Bay spine and The Grid remain in the instance.'])

    for state, slot, choice in itertools.product(itertools.product(choices, repeat=3), slots, choices):
        prior = state[slot - 1]
        if choice:
            slot_case(state, slot, choice, 'hover')
        if choice or prior:
            slot_case(state, slot, choice, 'stage')
        if choice != prior:
            for action in ('apply', 'cancel'):
                slot_case(state, slot, choice, action)

    open_card = 'Open View Template Library, scroll to the named card, and click its icon.'
    draft_change = 'Place a small lamp on the reserved clear tile inside this template’s editing border.'
    review_change = 'Click View Changes in Edit Template. Locate the matching Added small lamp row.'
    catalog_actions = [
        ('card-tooltip', ['Open View Template Library. Scroll to the named card and hover its icon.'],
         ['The card label matches, and its icon tooltip reads Edit followed by the full saved name.']),
        ('category', ['Open View Template Library and scroll to the matching category heading.'],
         ['The named card appears under the saved category heading and its displayed card count.']),
        ('focus', [open_card],
         ['Edit Template opens immediately at the named template in Fabric Templates.']),
        ('usages', [open_card, 'Hover the Edit Template map icon to confirm Show Usages, then click it.',
                    'Close Show Usages using its title-bar X.'],
         ['Usage details belong to the selected template. Closing them leaves Edit Template open.']),
        ('metadata-cancel', [open_card, 'Click the rename icon next to the template name.',
                             'Enter the original name plus [QA], then close Edit Metadata using its title-bar X.'],
         ['The metadata window closes and Edit Template retains the original name.']),
        ('metadata-save', [open_card, 'Click the rename icon next to the template name.',
                           'Enter the original name plus [QA], then click Save.',
                           'Reopen View Template Library and scroll to the renamed card.'],
         ['The new name appears in Edit Template and on the exact card in its original category.']),
        ('underlay', [open_card, 'Click the eye icon marked Toggle preview underlay, then click it again.'],
         ['Inherited geometry switches visibility and returns to its initial state.']),
        ('discard', [open_card, draft_change, review_change, 'Click Discard Changes.'],
         ['The added piece and change row disappear, and the previously published version is unchanged.']),
        ('commit', [open_card, draft_change, review_change, 'Click Stitch into Template.'],
         ['The added piece remains in the editor and the published draft has no pending change.']),
        ('world-return', [open_card, 'Click World in the workspace bar, then open View Template Library.'],
         ['The World view returns to Nauvis and the named card is still present.']),
        ('close-editor', [open_card, 'Click the Edit Template title-bar X.',
                          'Open View Template Library from the Fabric sidebar.'],
         ['Edit Template closes independently and the library opens again.']),
        ('reopen-library', ['Open View Template Library and locate the named card.',
                            'Close Collection using its title-bar X, reopen it, and locate the same card.'],
         ['No template editor is opened. The same card and category heading reappear.']),
        ('review-draft', [open_card, draft_change, review_change, 'Hover the Added small lamp row.'],
         ['The review row and its corresponding highlighted map position are visible together.']),
        ('cancel-anchor', [open_card, 'Click Change anchor or Select anchor for the prepared anchor row.',
                           'Close the anchor prompt using its title-bar X.'],
         ['The anchor prompt closes, and the prepared row retains its starting anchor or inactive state.']),
        ('version-list', [open_card, 'Click View Changes. Open the version dropdown, then dismiss it without selecting.'],
         ['The dropdown lists the current version and at least one prior version. The current draft remains active.']),
    ]
    placement_actions = [
        ('pick', 'From Edit Instance choose Add a Template and select this template.',
         'The named placement draft appears. The picker closes.'),
        ('hover', 'Open Add a Template and hover the named choice, then leave it.',
         'The map preview appears and clears on leave; no active placement is created.'),
        ('cancel', 'Create a placement draft for this template, then close the draft.',
         'The draft and preview disappear. The saved instance composition does not change.'),
        ('confirm', 'Choose this template and confirm an unobstructed compatible map placement.',
         'The reference row appears and Factorio shows a valid physical placement or construction orders.'),
        ('remove-cancel', 'Open this placed template’s removal prompt, then click Cancel.',
         'The prompt closes and the reference, preview and native work do not change.'),
        ('remove-confirm', 'Open this placed template’s removal prompt and click Remove.',
         'The prompt closes, the reference leaves the instance, and the next action opens.'),
        ('reopen', 'After applying placement of this template, close and reopen Edit Instance.',
         'The committed row reappears with the correct name and icon.'),
        ('read-details', 'Click the placed template row and open its placement settings, then close them.',
         'The dialog shows the selected reference’s position and closes independently.'),
        ('move-cancel', 'Open placement settings, stage a valid different position, then close the dialog.',
         'The preview clears and the original placement remains.'),
        ('rotate-preview', 'Open a new draft, rotate it using Factorio’s placement control, then cancel.',
         'The preview changes orientation and clears on cancel. The composition remains unchanged.'),
    ]
    for template in templates.values():
        name = template['name']
        priority = 22 - min(template.get('placement_count', 0), 12)
        for order, (action, steps, checks) in enumerate(catalog_actions):
            setup = {'template_id': template['id'], 'category': template['category']}
            if action in {'metadata-save', 'commit', 'discard', 'review-draft', 'cancel-anchor', 'version-list'}:
                setup['fixture'] = 'restorable copy of a settled sandbox save'
            if action in {'commit', 'discard', 'review-draft', 'version-list'}:
                setup.update(build_mode='instant', draft_site='clear tile inside the editing border', quickbar='Small lamp')
            if action == 'cancel-anchor':
                if template['id'] in {requester, provider}:
                    setup['anchor_row'] = 'existing Template anchor'
                elif template.get('slots'):
                    setup['anchor_row'] = 'existing Slot 1'
                else:
                    setup['anchor_row'] = 'use + Add a Slot on the fixture copy before recording; keep it inactive'
            if action == 'version-list':
                setup['versions'] = 'at least two published versions; prepare a visible lamp commit by GUI if only one exists'
            if action == 'underlay':
                if template.get('origin'):
                    action = 'metadata-dimensions'
                    steps = [open_card, 'Click the rename icon and read the layout line in Edit Metadata.',
                             'Close Edit Metadata using its title-bar X.']
                    checks = ['The layout line shows the saved dimensions and Origin Template.']
                else:
                    setup['underlay'] = 'choose a visible portion of the template with inherited or referenced geometry'
            add(priority + order, 'template-library', action, name, setup, steps, checks)
        if template.get('versions', 0) > 1:
            add(priority + 9, 'template-library', 'checkout', name,
                {'template_id': template['id'], 'category': template['category'], 'fixture': 'restorable copy with prior version'},
                [open_card, 'Open View Changes, select a prior version, and click Load into draft.'],
                ['The selected version is loaded into the draft. The published version remains active.'])
        if not template.get('origin') and template['prototype_counts']:
            for order, (action, step, outcome) in enumerate(placement_actions):
                robot_fixture = name in {'Bay spine', 'Bayspine Requester', 'Bayspine Provider',
                                         'Trash sender', 'Universal request'}
                mode = 'instant' if action in {'confirm', 'remove-confirm'} and not robot_fixture else 'robots'
                add(priority + order, 'instance-placement', action, name,
                    {'template_id': template['id'], 'build_mode': mode,
                     'placed': action in {'remove-cancel', 'remove-confirm', 'reopen', 'read-details', 'move-cancel'}},
                    [step], [outcome])

    prototypes = Counter()
    for row in templates.values():
        prototypes.update(row['prototype_counts'])
    for rank, (prototype, _) in enumerate(sorted(prototypes.items(), key=lambda item: (-item[1], item[0]))[:20]):
        for action, step, check in (
            ('place', 'Place the entity from the Factorio quickbar on a prepared legal footprint.',
             'The expected entity and intended orientation are visible.'),
            ('remove', 'Select the entity with Factorio’s deconstruction planner.',
             'The correct entity has a red removal mark and a different neighboring entity is unmarked.'),
            ('cancel-remove', 'Undo the pending deconstruction with the planner cancellation gesture.',
             'The exact entity stays present and its removal mark disappears.'),
            ('finish-remove', 'Mark the entity for deconstruction at a stocked, powered robot site and observe the native job.',
             'A robot takes the selected entity and the adjacent entity stays in place.'),
            ('ghost', 'Use ghost build at the prepared footprint while its supply is withheld.',
             'Factorio shows a construction ghost with the correct position and orientation.'),
            ('cancel-ghost', 'Remove the pending ghost with the native deconstruction planner.',
             'The ghost disappears and the neighboring physical entity stays in place.'),
        ):
            add(20 + rank, 'native-entities', action, prototype,
                {'prototype': prototype, 'footprint': 'prepared compatible terrain and required connections'},
                [step], [check])

    cases.sort(key=lambda c: (c['priority'], c['family'], c['action'], c['target'], json.dumps(c['setup'], sort_keys=True)))
    keys = {(c['family'], c['action'], c['target'], json.dumps(c['setup'], sort_keys=True)) for c in cases}
    assert len(keys) == len(cases), 'Duplicate desktop test actions'
    available = {'bay-slots': 432, 'template-library': 275, 'instance-placement': 170,
                 'native-entities': 120, 'instance-removal': 3}
    selected = []
    for case in cases:
        family = case['family']
        if available[family]:
            selected.append(case)
            available[family] -= 1
    assert len(selected) == 1000, available
    for index, case in enumerate(selected, 1):
        yield {'case_id': f'GUI-{index:04d}', **case}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('inventory', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    source = args.inventory.read_bytes()
    inventory = json.loads(source)
    cases = list(make_cases(inventory))
    envelope = {'inventory_sha256': hashlib.sha256(source).hexdigest(),
                'world': inventory['world'], 'case_count': len(cases), 'cases': cases}
    args.output.write_text(json.dumps(envelope, indent=2, ensure_ascii=False) + '\n')


if __name__ == '__main__':
    main()
