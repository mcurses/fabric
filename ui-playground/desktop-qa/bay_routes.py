"""Exercise Bay spine slot states with the real desktop picker and map."""
from pathlib import Path
from math import sqrt

from bay_scoped_text import BayPanels, fallback_enabled, read_control
from bay_witness import NativeSlotWitness, scene_edges
from library_routes import Box, RouteError, normalized
from placement_routes import PlacementRoute


NAMES = {0: 'Empty', 6: 'Bayspine Requester', 7: 'Bayspine Provider'}


class BayRoute(PlacementRoute):
    def zoomed_require(self, frame, text, region):
        matches = [label for label in self.vision.focused_labels(frame, region)
                   if normalized(label.text) == normalized(text)]
        if len(matches) != 1:
            raise RouteError(f'{text!r} was not uniquely visible in the magnified region of {frame.path.name}')
        return matches[0]

    def slot_rows(self, frame):
        editor = self.panel(frame, 'Edit Instance')
        rows = Box(editor.left, editor.top + round(120*self.scale),
                   editor.right, editor.top + round(258*self.scale))
        cached = getattr(self, '_slot_labels', None)
        if not cached or cached[0] != frame.path or cached[1] != rows:
            cached = (frame.path, rows, self.vision.focused_labels(frame, rows))
            self._slot_labels = cached
        return editor, cached[2]

    def row(self, frame, slot):
        editor, labels = self.slot_rows(frame)
        headers = [label for label in labels if normalized(label.text) == f'slot {slot}']
        if len(headers) == 1:
            header = headers[0]
        else:
            dock = Box(editor.left, editor.top + round(120*self.scale),
                       editor.left + round(105*self.scale), editor.top + round(435*self.scale))
            header = self.zoomed_require(frame, f'Slot {slot}', dock)
        row = Box(header.box.right + round(6 * self.scale),
                  header.box.top - round(7 * self.scale), editor.right,
                  header.box.bottom + round(8 * self.scale))
        return editor, row

    def slot_value(self, frame, slot, value):
        _, labels = self.slot_rows(frame)
        _, row = self.row(frame, slot)
        text = NAMES[value]
        matches = [label for label in labels if row.contains(*label.box.center)
                   and normalized(label.text) == normalized(text)]
        return matches[0] if len(matches) == 1 else self.zoomed_require(frame, text, row)

    def values(self, frame, assignments):
        for slot, value in enumerate(assignments, 1):
            self.slot_value(frame, slot, value)

    def open_picker(self, frame, slot, current):
        self.pointer('click', self.slot_value(frame, slot, current).box.center)
        panel, _ = self.wait_title('Select Template')
        return panel

    def empty_slot_point(self, editor, row):
        return round(editor.right - 20*self.scale), row.center[1]

    def pick_option(self, frame, value):
        panel = self.panel(frame, 'Select Template')
        search_area = Box(panel.left, panel.top, panel.right, panel.top + round(110*self.scale))
        try:
            search = self.zoomed_require(frame, 'Search', search_area)
            neutral = (panel.center[0], search.box.bottom + round(16*self.scale))
            results_top = search.box.bottom + round(22*self.scale)
        except RouteError:
            neutral, results_top = self.search_behind_tip(frame, panel)
        results = Box(panel.left, results_top, panel.right, panel.top + round(380*self.scale))
        options = [item for item in self.vision.focused_labels(frame, results)
                   if normalized(item.text) == normalized(NAMES[value])]
        if not options:
            raise RouteError(f'The picker did not offer {NAMES[value]}')
        return min(options, key=lambda item: item.box.top), neutral

    def search_behind_tip(self, frame, panel):
        upper_picker = Box(max(0,panel.left-round(165*self.scale)), panel.top,
                           panel.right, panel.top+round(211*self.scale))
        labels = self.vision.focused_labels(frame, upper_picker)
        if not any(normalized(label.text).startswith('new tip') for label in labels):
            raise RouteError(f'The real Search control was not visible in {frame.path.name}')
        headers = [label for label in labels if normalized(label.text) == 'most common']
        if len(headers) != 1:
            raise RouteError('The vanilla tip obscures the actual picker results heading')
        header = headers[0]
        x = panel.right-round(117*self.scale)
        y = header.box.top-round(36*self.scale)
        radius = round(31*self.scale)
        pixels = iter(self.vision.pixels(frame, Box(x-radius,y-2,x+radius,y+3)))
        pale = sum(r > 190 and g > 170 and b > 130 and r > g > b
                   for r, g, b in zip(pixels, pixels, pixels))
        if pale < 9*radius:
            raise RouteError('The vanilla tip obscures the actual Search input field')
        return (x,y), header.box.bottom

    def change_draft(self, frame, slot, current, value, native=None, capture_preview=False):
        if value:
            picker = self.open_picker(frame, slot, current)
            option, neutral = self.pick_option(picker, value)
            if native or capture_preview:
                self.pointer('move', neutral)
                self.sleep(.35)
                neutral_frame = self.frame('focused-native-baseline' if native else 'cancel-preview-baseline')
                if native:
                    native.verify_camera(neutral_frame)
                if capture_preview:
                    self.cancel_preview_baseline = neutral_frame
            self.pointer('click', option.box.center)
        else:
            editor, row = self.row(frame, slot)
            if capture_preview:
                self.pointer('move', (editor.center[0], editor.top+round(13*self.scale)))
                self.sleep(.35)
                self.cancel_preview_baseline = self.frame('cancel-preview-baseline')
            self.click_tooltip(self.empty_slot_point(editor, row), 'Empty this slot', (0, -8, 8, -15))
        self.sleep(.45)
        staged = self.frame('draft')
        self.expect_closed(staged, 'Select Template')
        return staged

    def prepare_native(self, before, target, prior, choice, native):
        if choice:
            # Focus via the real picker once, then close it so the native inspector is visible.
            self.open_picker(before, target, prior)
            self.close('Select Template')
        baseline = native.baseline()
        return self.frame(), baseline

    def apply_labels(self, frame, editor):
        _, last_slot = self.row(frame, 3)
        bounds = Box(editor.left, last_slot.bottom - round(4 * self.scale),
                     editor.right, last_slot.bottom + round(97 * self.scale))
        return self.vision.focused_labels(frame, bounds)

    def expect_unstaged(self, frame):
        editor, last_slot = self.row(frame, 3)
        controls = self.apply_labels(frame, editor)
        if any(normalized(label.text) == 'apply' for label in controls):
            raise RouteError('The slot editor still offers Apply for a staged change')
        add = [label for label in controls if normalized(label.text).startswith('add a ')]
        if len(add) != 1 or not 0 < add[0].box.center[1] - last_slot.bottom <= round(58*self.scale):
            raise RouteError('Add a Template is not visible in the unstaged slot layout')

    def verify_cancel_preview(self, baseline, draft, closed, target, choice):
        mode = 'focused' if choice else 'original'
        scene = self.fixture.get('native_slot_witnesses', {}).get(mode, {}).get(str(target), {})
        if not scene.get('measured'):
            raise RouteError(f'Calibrate the {mode} Slot {target} camera before checking cancellation')
        camera = Box(*scene['registration_region'])
        original_edges = scene_edges(self.vision, baseline, camera)
        original_energy = sum(edge*edge for edge in original_edges)
        for frame in (draft, closed):
            edges = scene_edges(self.vision, frame, camera)
            energy = sum(edge*edge for edge in edges)
            similarity = sum(a*b for a, b in zip(original_edges, edges))/sqrt(max(1, original_energy*energy))
            if min(original_energy, energy) < 35000 or similarity < scene.get('minimum_camera_similarity', .88):
                raise RouteError(f'The native camera moved before the old draft could be checked ({similarity:.2f})')

        region = self.read_map_region('slot_focused_map_region' if choice else 'slot_map_region')
        editor = self.panel(draft, 'Edit Instance')
        visible = Box(max(region.left, editor.right+round(9*self.scale)), region.top, region.right, region.bottom)
        original, staged, cleared = [self.vision.blue_mask(frame, visible) for frame in (baseline, draft, closed)]
        tolerance = max(1, round(len(original)*float(self.fixture.get('slot_preview_blue_tolerance', .006))))
        added = sum(b and not a for a,b in zip(original,staged))
        remaining = sum(c and not a for a,c in zip(original,cleared))
        retained = sum(b and c and not a for a,b,c in zip(original,staged,cleared))
        if choice and added <= tolerance:
            raise RouteError('The changed slot never displayed a measurable cyan draft before cancellation')
        if remaining > tolerance or (choice and retained > max(1, round(added*.10))):
            raise RouteError(f'The closed slot still shows new cyan pixels ({remaining}, with {retained} from its draft)')
        self.witness(f'Closing restored the original camera footprint, with {remaining} new cyan pixels remaining out of {added} in the draft.')

    def wait_applied(self, draft, editor):
        apply = [label for label in self.apply_labels(draft, editor) if normalized(label.text) == 'apply']
        if len(apply) != 1:
            raise RouteError('Apply is not uniquely visible in the staged slot panel')
        self.pointer('click', apply[0].box.center)
        self.sleep(.12)
        frames = []
        for _ in range(6):
            frame = self.frame()
            frames.append(frame)
            panel = self.panel(frame, 'Edit Instance')
            _, last_slot = self.row(frame, 3)
            controls = self.apply_labels(frame, panel)
            add = next((label for label in controls if normalized(label.text).startswith('add a ')), None)
            # When Apply closes, Add a Template moves directly below the last slot.
            if add and 0 < add.box.center[1] - last_slot.bottom <= round(58 * self.scale):
                return frame, frames
            self.sleep(.22)
        raise RouteError('The edited slot did not finish applying through the on-screen editor.')

    def run(self):
        setup = self.case['setup']
        original = list(setup['assignments'])
        target = setup['slot']
        choice = setup['choice']
        action = self.case['action']
        prior = original[target - 1]
        proposed = original.copy()
        proposed[target - 1] = choice
        self.editor()
        self.before = self.frame('before')
        self.values(self.before, original)

        if action == 'hover':
            picker = self.open_picker(self.before, target, prior)
            option, search_field = self.pick_option(picker, choice)
            region = self.read_map_region('slot_map_region')
            self.pointer('move', search_field)
            self.sleep(.30)
            baseline = self.vision.underlay_coverage(self.frame('preview-baseline'), region)
            self.pointer('move', option.box.center)
            self.sleep(.55)
            self.action = self.frame('action')
            difference_expected = prior != choice
            hover = self.vision.underlay_coverage(self.action, region)
            tolerance = float(self.fixture.get('slot_preview_blue_tolerance', .006))
            if (hover > baseline + tolerance) != difference_expected:
                raise RouteError(f'The slot hover preview did not match the expected map change ({baseline:.3%} → {hover:.3%})')
            # Even an unchanged choice must be hovered in the actual picker.
            padding = round(17 * self.scale)
            x, y = option.box.right + padding, option.box.center[1]
            swatch = self.vision.pixels(self.action, Box(x-3, y-2, x+3, y+2))
            amber = sum(r > 150 and r > 1.2*g and b < 90
                        for r,g,b in zip(swatch[0::3], swatch[1::3], swatch[2::3]))
            if amber < 8:
                raise RouteError('The actual slot choice did not highlight under the pointer')
            self.pointer('move', search_field)
            self.sleep(.42)
            self.after = self.frame('after')
            cleared = self.vision.underlay_coverage(self.after, region)
            if cleared > baseline + tolerance:
                raise RouteError(f'The slot hover preview stayed visible after leaving ({baseline:.3%} → {cleared:.3%})')
            self.values(self.after, original)
            self.expect_unstaged(self.after)
            self.witness('The hovered footprint matches the requested change at the calibrated map slot.' if difference_expected
                         else 'The map shows the existing footprint without a second visible build order.')
            self.witness('Pointer leave restored the map region with no staged change.')
            self.witness('All three initial slot rows still show their original values.')
        else:
            native = NativeSlotWitness(self, target, prior, choice) if action in {'apply','stage'} and choice != prior else None
            start, baseline = self.prepare_native(self.before, target, prior, choice, native) if native else (self.before, None)
            draft = self.change_draft(start, target, prior, choice, native, capture_preview=action == 'cancel' and choice != prior)
            self.values(draft, proposed)
            editor = self.panel(draft, 'Edit Instance')
            if action == 'stage':
                self.action = self.frame('action')
                offer = any(normalized(label.text) == 'apply' for label in self.apply_labels(draft, editor))
                if offer != (choice != prior):
                    raise RouteError('Apply visibility does not match the staged slot change')
                if native:
                    native.staged(baseline)
                    staged = self.frame('stage-native-verified')
                    self.values(staged, proposed)
                    panel = self.panel(staged, 'Edit Instance')
                    if not any(normalized(label.text) == 'apply' for label in self.apply_labels(staged, panel)):
                        raise RouteError('Apply did not stay available while verifying the uncommitted native sites')
                self.witness(f'Slot {target} displays {NAMES[choice]} after the picker closes.')
                self.witness('Apply is shown for the staged change.' if offer else 'The existing choice creates no new staged edit.')
                self.witness('The other two slots retain their original values.')
            elif action == 'cancel':
                self.action = self.frame('action')
                self.close('Edit Instance')
                closed = self.frame('dialog-closed')
                self.expect_closed(closed, 'Edit Instance')
                if choice != prior:
                    self.verify_cancel_preview(self.cancel_preview_baseline, draft, closed, target, choice)
                self.editor()
                self.after = self.frame('after')
                self.values(self.after, original)
                self.expect_unstaged(self.after)
                self.witness('Reopening the editor shows all three applied values, without the draft.')
                self.witness('The editor closed and the real Edit instance control reopened it.')
            elif action == 'apply':
                settled, frames = self.wait_applied(draft, editor)
                self.values(settled, proposed)
                self.action = native.applied(baseline, frames)
                next_slot = 1 if target == 3 else target + 1
                current = self.frame('before-next-picker')
                self.after = self.open_picker(current, next_slot, proposed[next_slot - 1])
                self.values(self.after, proposed)
                self.witness('Apply committed the requested assignments and the next real slot picker opened.')
                self.witness('Both unrelated slots retained their original values.')
            else:
                raise RouteError(f'Unknown Bay spine action {action!r}')
        self.evidence()
        return {'checks': self.checks, 'captures': {role: Path(getattr(self, role).path)
                                                    for role in ('before', 'action', 'after')}}


class ScopedBayRoute(BayPanels, BayRoute):
    def empty_slot_point(self, editor, row):
        y = row.center[1]
        return (911 if y >= 730 else 899), y

    def editor(self):
        frame, panel = super().editor()
        for opened in range(2):
            for _ in range(3):
                labels = tuple(self.bay_slot_labels(frame))
                headers = [label for label in labels if label.text.startswith('Slot ')]
                if len(headers) == 3 and all(label.box.top < 688 for label in headers):
                    return frame, panel
                if (opened == 0 and self.case['action'] in {'apply', 'stage'}
                        and len(headers) == 3 and all(730 <= label.box.top < 798 for label in headers)):
                    # Some saved layouts place the three slot controls below
                    # the frame. Reopening switches to a different camera.
                    # Read every assignment before using the visible rows.
                    self.values(frame, self.case['setup']['assignments'])
                    return frame, panel
                self.sleep(.20)
                frame = self.frame()
                panel = self.panel(frame, 'Edit Instance')
            if opened == 0:
                self.close('Edit Instance')
                frame, panel = super().editor()
        raise RouteError('The three Bay slot rows did not finish moving into the editor')

    def slot_rows(self, frame):
        editor = self.panel(frame, 'Edit Instance')
        return editor, tuple(self.bay_slot_labels(frame))

    def pick_option(self, frame, value):
        panel = self.panel(frame, 'Select Template')
        search = read_control(frame, (1636, 157, 1698, 177), ('Search',))
        if search:
            neutral = panel.center[0], search.box.bottom + round(16*self.scale)
        else:
            neutral, _ = self.search_behind_tip(frame, panel)
        matches = [label for label in self.bay_picker_rows(frame) if label.text == NAMES[value]]
        if not matches:
            raise RouteError(f'The picker did not offer {NAMES[value]}')
        return matches[0], neutral

    def apply_labels(self, frame, editor):
        labels = []
        apply = read_control(frame, (754, 699, 807, 721), ('Apply',))
        if apply:
            labels.append(apply)
        for offset in (0, 39):
            add = read_control(frame, (629, 699+offset, 739, 718+offset), ('+ Add a Template',))
            if add:
                labels.append(add)
        return labels


def run_bay_case(desktop, case, fixture, vision=None):
    route = ScopedBayRoute if fallback_enabled(fixture) else BayRoute
    return route(desktop, case, fixture, vision).run()
