"""Visible instance-placement routes using the Mac Mini desktop adapter."""
from decimal import Decimal
from math import sqrt
from pathlib import Path
import re

from bay_witness import scene_edges
from library_routes import Box, LibraryRoute, RouteError, normalized, template_caption_forms
from native_routes import blue_ghost
import placement_scoped
import scoped_text


class PlacementRoute(LibraryRoute):
    TITLES = {**LibraryRoute.TITLES, 'Edit Instance': 420, 'Add a Template': 380,
              'Select Template': 360, 'Remove Template?': 250, 'Edit placement': 350,
              'Patches': 420, 'Position': 320}

    def scoped_mode(self):
        mode = self.case['setup'].get('build_mode')
        if self.fixture.get('placement_scoped_ocr') and mode in placement_scoped.DIALOGS:
            return mode
        return None

    def scoped_dialog(self, text, enabled=False):
        mode = self.scoped_mode()
        for _ in range(8):
            frame = self.frame()
            label = placement_scoped.dialog(frame, mode, text, enabled=enabled)
            if label:
                return frame, label
            self.sleep(.22)
        raise RouteError(f'The placement control {text!r} was not visible in its calibrated region')

    def title(self, frame, title):
        build_mode = self.case['setup'].get('build_mode')
        if build_mode is None:
            return super().title(frame, title)
        scoped = self.scoped_mode()
        if scoped:
            if title == 'Edit Instance':
                return placement_scoped.editor(frame)
            if title == 'Remove Template?':
                return placement_scoped.label(scoped_text.control(frame.path, 'remove-dialog'))
            if title in {'Add a Template', 'Select Template', 'Position', 'Patches', 'Edit placement'} and title in placement_scoped.DIALOGS[scoped]:
                return placement_scoped.dialog(frame, scoped, title)
        robots = build_mode == 'robots'
        if title == 'Add a Template':
            expected = 'add a template'
            def heading(item):
                return normalized(item.text) == expected and not item.text.lstrip().startswith('+')
            headings = [item for item in self.vision.labels(frame, frame.bounds) if heading(item)]
            if not headings:
                w, h = frame.bounds.width, frame.bounds.height
                x0, x1 = (.81, .99) if robots else (.39, .64)
                region = Box(round(w*x0), round(h*.25), round(w*x1), round(h*.55))
                headings = [item for item in self.vision.focused_labels(frame, region) if heading(item)]
            return headings[0] if len(headings) == 1 else None
        if title == 'Position' and robots:
            middle = Box(round(frame.bounds.width*.25), round(frame.bounds.height*.18),
                         round(frame.bounds.width*.73), round(frame.bounds.height*.78))
            return self.label(frame, title, middle)
        if title == 'Select Template':
            hint = self.label(frame, 'Hover for preview')
            if not hint:
                w, h = frame.bounds.width, frame.bounds.height
                labels = self.vision.focused_labels(frame, Box(round(w*(.82 if robots else .39)),
                    round(h*(.08 if robots else .19)), round(w*(.99 if robots else .64)),
                    round(h*(.20 if robots else .60))))
                hint = next((item for item in labels if normalized(item.text) == 'hover for preview'), None)
            if hint:
                header = Box(max(0,hint.box.left - round(20*self.scale)),
                             max(0,hint.box.top - round(34*self.scale)),
                             min(frame.bounds.right,hint.box.left + round(335*self.scale)), hint.box.top)
                found = self.label(frame, title, header)
                if found:
                    return found
                labels = [item for item in self.vision.focused_labels(frame, header)
                          if normalized(item.text) == 'select template']
                return labels[0] if len(labels) == 1 else None
        return super().title(frame, title)

    def ensure_editor(self):
        if not self.scoped_mode():
            return super().ensure_editor()
        frame = self.frame()
        if placement_scoped.map_editor(frame):
            return
        edit = placement_scoped.edit_on_map(frame)
        if not edit:
            return super().ensure_editor()
        self.pointer('click', edit.box.center)
        for _ in range(5):
            self.sleep(.28)
            if placement_scoped.map_editor(self.frame()):
                return
        raise RouteError('Factorio did not open Map editor after one click on Edit on Map')

    def editor(self):
        frame = self.frame()
        if not self.title(frame, 'Edit Instance'):
            if self.scoped_mode():
                status = placement_scoped.editor_status(frame)
                if not status:
                    raise RouteError('Edit instance was not visible at its measured minimap control')
                self.pointer('click', status.box.center)
                frame, title = self.wait_title('Edit Instance')
                return frame, self.panel(frame, 'Edit Instance', title)
            # The status button is in the minimap column.
            right = Box(round(frame.bounds.width * .84), round(frame.bounds.height * .28),
                        frame.bounds.right, round(frame.bounds.height * .50))
            self.click_label('Edit instance', right, focused=True)
            frame, _ = self.wait_title('Edit Instance')
        return frame, self.panel(frame, 'Edit Instance')

    def named_row(self, frame, panel):
        row = placement_scoped.sidebar_row(frame, self.name) if self.scoped_mode() else None
        if self.scoped_mode() == 'robots' and self.case['action'] in {'reopen','read-details','move-cancel','remove-cancel'}:
            if not row:
                raise RouteError(f'The exact committed {self.name} row was not visible')
            return row
        row = row or self.label(frame, self.name, panel) or self.label(frame, self.name, panel, partial=True)
        if not row:
            captions = template_caption_forms(self.name)
            matches = [label for label in self.vision.focused_labels(frame, panel)
                       if normalized(label.text) in captions or
                       normalized(label.text) in {caption+' draft' for caption in captions}]
            if len(matches) != 1:
                raise RouteError(f'{self.name!r} was not uniquely visible in {frame.path.name}')
            row = matches[0]
        if normalized(row.text).split()[-1:] == ['draft']:
            raise RouteError(f'{self.name} is still an uncommitted draft')
        return row

    def reference_order(self, frame, panel):
        row = self.named_row(frame, panel)
        if self.scoped_mode() == 'robots':
            origin = placement_scoped.sidebar_row(frame, 'Placement QA origin')
            if not origin:
                raise RouteError('The original instance origin row was not visible')
            return row.box.center[1] < origin.box.center[1], placement_scoped.apply_order(frame)
        labels = self.vision.focused_labels(frame, panel)
        origin = [label for label in labels if normalized(label.text) == 'placement qa origin']
        if len(origin) != 1:
            raise RouteError('The placement fixture origin row was not uniquely visible')
        pending = any(normalized(label.text) == 'apply order' for label in labels)
        return row.box.center[1] < origin[0].box.center[1], pending

    def empty_composition(self, frame):
        if self.scoped_mode():
            if not placement_scoped.empty_composition(frame):
                raise RouteError('The original visible origin and empty composition were not restored')
            return
        panel = self.panel(frame, 'Edit Instance')
        labels = {normalized(label.text) for label in self.vision.focused_labels(frame, panel)}
        if not {'placement qa origin', 'add a template'} <= labels:
            raise RouteError('The original empty instance and Add a Template control must be visible')
        target = f' {normalized(self.name)} '
        if any(target in f' {text} ' or f' draft ' in f' {text} ' for text in labels):
            raise RouteError('A placement or draft row is still visible after cancellation')

    def reference_icon(self, panel, row):
        y = row.box.center[1]
        return Box(panel.left+round(22*self.scale), y-round(12*self.scale),
                   panel.left+round(46*self.scale), y+round(12*self.scale))

    def verify_reference_icon(self, before, after, first, last):
        image = self.vision.pixels(before, first)
        shades = sorted(sum(image[i:i+3])/3 for i in range(0,len(image),3))
        if shades[len(shades)*9//10] - shades[len(shades)//10] < 17:
            raise RouteError('The starting instance row has no distinct visible icon')
        for dx in (0,-1,1):
            for dy in (0,-1,1,-2,2):
                region = Box(last.left+dx,last.top+dy,last.right+dx,last.bottom+dy)
                pixels = self.vision.pixels(after, region)
                if sum(abs(a-b) for a,b in zip(image,pixels))/len(image) <= 7:
                    return
        raise RouteError('The visible reference icon changed when reopening the editor')

    def verify_position_fields(self, frame, fields, labels):
        expected = self.fixture.get('expected_placement_offsets', [0,0])
        if len(expected) != len(labels):
            raise RouteError('The inspected placement requires both expected offsets')
        reference_glyph = self.fixture.get('offset_zero_glyph')
        for label, value in zip(labels, expected):
            x = fields.left + round(120*self.scale)
            y = label.box.center[1]
            field = Box(x, y-round(8*self.scale), x+round(64*self.scale), y+round(9*self.scale))
            numbers = [candidate.text.strip().replace('−','-')
                       for candidate in self.vision.focused_labels(frame, field)]
            numeric = [Decimal(text) for text in numbers if re.fullmatch(r'[+-]?\d+(?:\.\d+)?',text)]
            if numeric == [Decimal(str(value))]:
                continue
            if numeric or value != 0 or not reference_glyph:
                raise RouteError(f'{label.text} did not visibly display the expected value {value}')
            bitmap = self.vision.pixels(frame, field)
            gray = [sum(bitmap[i:i+3])/3 for i in range(0,len(bitmap),3)]
            background = sorted(gray)[len(gray)*3//5]
            ink = {(i%field.width,i//field.width) for i,v in enumerate(gray) if v < background-34}
            if not ink:
                raise RouteError(f'{label.text} has no visible value')
            left, top = min(x for x,y in ink), min(y for x,y in ink)
            right, bottom = max(x for x,y in ink), max(y for x,y in ink)
            glyph = [''.join('#' if (x,y) in ink else '.' for x in range(left,right+1))
                     for y in range(top,bottom+1)]
            if glyph != reference_glyph:
                raise RouteError(f'{label.text} does not match the visible zero from its exact fixture')

    def removal_site(self, witness, capture, locked_point=None):
        x,y = witness['point']
        points = [locked_point] if locked_point else [(x+dx,y+dy) for dx,dy in witness.get('probe_offsets', [(0,0)])]
        inspector = Box(*witness['inspector'])
        region = Box(*witness['region'])
        for point in points:
            if not region.contains(*point):
                continue
            self.pointer('move', point)
            self.sleep(.35)
            frame = self.frame(capture)
            try:
                scoped_title = placement_scoped.inspector_title(frame, [witness['caption']], inspector) if self.scoped_mode() else None
                if not scoped_title:
                    self.focus_control(frame, witness['caption'], inspector)
                if witness.get('body_caption'):
                    self.focus_control(frame, witness['body_caption'], inspector)
            except RouteError:
                continue
            if self.label(frame, 'Ghost', inspector, partial=True):
                raise RouteError('The calibrated removal target must be the existing native body')
            return frame,point
        raise RouteError('The original removal site did not show its expected native inspector')

    def deconstruction_pixels(self, frame, region):
        colors = self.vision.pixels(frame, region)
        return sum(r>125 and r>1.7*g and r>1.7*b for r,g,b in zip(colors[0::3],colors[1::3],colors[2::3]))

    def unchanged_native_footprint(self, before, after, region, witness):
        if self.vision.difference(before, after, region) <= witness.get('map_difference_max', 2.0):
            return True
        minimum = witness.get('scene_min_similarity')
        if minimum is None:
            return False
        # Registered edges preserve the shape test when daytime shading changes.
        original, current = [scene_edges(self.vision, frame, region) for frame in (before, after)]
        original_energy = sum(edge*edge for edge in original)
        current_energy = sum(edge*edge for edge in current)
        if min(original_energy, current_energy) < 35000:
            return False
        return sum(a*b for a,b in zip(original,current))/sqrt(original_energy*current_energy) >= minimum

    def close(self, title, offsets=(0,-8,8), focused_region=None):
        if self.scoped_mode() != 'robots' or title not in placement_scoped.CLOSE_CONTROLS:
            return super().close(title, offsets, focused_region)
        self.wait_title(title)
        (x, y), _, _ = placement_scoped.CLOSE_CONTROLS[title]
        hover_offsets = (0, -8, -13) if title == 'Edit placement' else (0,)
        for offset in hover_offsets:
            target = (x+offset, y)
            self.pointer('move', target)
            self.sleep(.74)
            if placement_scoped.close_hover(self.frame(), title, offset):
                break
        else:
            raise RouteError(f'The {title} Close icon did not visibly highlight with its tooltip')
        self.pointer('click', target)
        for _ in range(5):
            self.sleep(.18)
            if not self.title(self.frame(), title):
                return
        raise RouteError(f'{title} remained open after one click on its visible Close control')

    def expect_closed(self, frame, title):
        if self.title(frame, title):
            raise RouteError(f'{title} is still visible in {frame.path.name}')

    def picker_option_button(self, frame, panel, label):
        y = label.box.center[1]
        patch = Box(panel.right-round(96*self.scale), y-2,
                    panel.right-round(56*self.scale), y+3).clip(frame.bounds)
        colors = iter(self.vision.pixels(frame, patch))
        button = sum(min(r,g,b) > 87 or (r > 153 and g > 87 and b < 90)
                     for r,g,b in zip(colors,colors,colors))
        return button >= .80*patch.width*patch.height

    def scoped_candidate(self, mode):
        frame, _ = self.editor()
        add = placement_scoped.sidebar_add(frame)
        if not add:
            raise RouteError('The visible instance has no matching + Add a Template control')
        self.pointer('click', add.box.center)
        _, picker = self.scoped_dialog('Click to select', enabled=True)
        self.pointer('click', picker.box.center)
        self.scoped_dialog('Select Template')
        self.desktop.type_text(self.name)
        self.sleep(.40)
        for _ in range(6):
            frame = self.frame()
            search = placement_scoped.dialog(frame, mode, 'Search')
            option = placement_scoped.candidate(frame, mode, self.name, self.fixture.get('picker_label_glyph'))
            if search and option:
                return frame, option, search
            self.sleep(.25)
        raise RouteError(f'The filtered picker has no visible button with the exact label {self.name!r}')

    def candidate(self):
        mode = self.scoped_mode()
        if mode:
            return self.scoped_candidate(mode)
        frame, region = self.editor()
        self.click_label('Add a Template', region)
        frame, _ = self.wait_title('Add a Template')
        panel = self.panel(frame, 'Add a Template')
        first = Box(panel.left, panel.top+round(45*self.scale), panel.right, panel.top+round(105*self.scale))
        available = {'click to select', 'select template'}
        labels = self.vision.focused_labels(frame, first)
        control = next((item for item in labels if normalized(item.text) in available), None)
        if not control:
            raise RouteError('The add panel has no visible template picker control')
        self.pointer('click', control.box.center)
        frame, _ = self.wait_title('Select Template')
        self.desktop.type_text(self.name)
        self.sleep(.35)
        frame, _ = self.wait_title('Select Template')
        panel = self.panel(frame, 'Select Template')
        search = self.focus_control(frame, 'Search', Box(panel.left, panel.top, panel.right,
                                                         min(panel.bottom, panel.top+round(105*self.scale))))
        results = Box(panel.left, search.box.bottom + round(31 * self.scale), panel.right, panel.bottom)
        expected = template_caption_forms(self.name)
        def named(item):
            text = normalized(item.text)
            prefix, _, suffix = text.partition(' ')
            return text in expected or (len(prefix) <= 2 and suffix in expected)
        def options(labels):
            return [item for item in labels if named(item) and self.picker_option_button(frame, panel, item)]
        matches = options(self.vision.labels(frame, results))
        if not matches:
            matches = options(self.vision.focused_labels(frame, results))
        if not matches:
            raise RouteError(f'The actual picker offers no visible button named {self.name!r}')
        return frame, min(matches, key=lambda item: item.box.top), search

    def choose(self, option):
        self.pointer('click', option.box.center)
        mode = self.scoped_mode()
        if mode:
            for _ in range(8):
                self.sleep(.22)
                frame = self.frame()
                if self.title(frame, 'Select Template') or not self.title(frame, 'Add a Template'):
                    continue
                if placement_scoped.chosen(frame, mode, self.name, self.fixture.get('selected_label_glyph')):
                    return frame
            raise RouteError(f'The picker did not close with {self.name!r} visibly selected after one click')

        for _ in range(5):
            self.sleep(.22)
            frame = self.frame()
            if self.title(frame, 'Select Template'):
                continue
            panel = self.panel(frame, 'Add a Template')
            selected = Box(panel.left, panel.top, panel.right,
                           min(panel.bottom, panel.top+round(106*self.scale)))
            try:
                self.focus_control(frame, self.name, selected)
            except RouteError:
                captions = template_caption_forms(self.name)
                matches = [label for label in self.vision.focused_labels(frame, selected)
                           if normalized(label.text) in captions]
                if len(matches) != 1:
                    raise
            return frame
        raise RouteError('The placement picker remained open after one click on the visible template')

    def assert_map_change(self, previous, current, field='map_region', changed=True):
        region = self.read_map_region(field)
        magnitude = self.vision.difference(previous, current, region)
        threshold = float(self.fixture.get('map_change_threshold', .45))
        if (magnitude >= threshold) != changed:
            expectation = 'a visible change' if changed else 'a stable image'
            raise RouteError(f'Expected {expectation} in the calibrated map region, observed difference {magnitude:.3f}')
        return magnitude

    def open_custom(self):
        mode = self.scoped_mode()
        if mode and 'Custom' in placement_scoped.DIALOGS[mode]:
            _, cell_origin = self.scoped_dialog('Cell origin', enabled=True)
            self.pointer('click', cell_origin.box.center)
            self.scoped_dialog('Position')
            _, custom = self.scoped_dialog('Custom', enabled=True)
            self.pointer('click', custom.box.center)
            return self.wait_title('Add a Template')[0]
        frame, _ = self.wait_title('Add a Template')
        self.click_label('Cell origin', self.panel(frame, 'Add a Template'))
        frame, _ = self.wait_title('Position')
        panel=self.panel(frame,'Position')
        options=Box(panel.left,panel.top,panel.right,min(panel.bottom,panel.top+round(125*self.scale)))
        custom=self.label(frame,'Custom',options)
        if not custom:
            labels=[item for item in self.vision.focused_labels(frame,options) if normalized(item.text)=='custom']
            if len(labels)!=1: raise RouteError('Cannot see the native Custom position choice')
            custom=labels[0]
        self.pointer('click',custom.box.center)
        return self.wait_title('Add a Template')[0]

    def focus_committed_reference(self):
        self.ensure_editor()
        frame,panel = self.editor()
        self.pointer('click', self.named_row(frame,panel).box.center)
        self.wait_title('Patches')
        self.close('Patches')

    def native_placement(self):
        witness = self.fixture.get('construction_witness')
        if not witness:
            raise RouteError('Calibrate an actual construction entity and its native inspector before confirming')
        if witness.get('focus_committed_reference'):
            self.focus_committed_reference()
        if witness.get('camera_actions'):
            self.desktop.push(*witness['camera_actions'])
        robots = self.case['setup']['build_mode'] == 'robots'
        captions = witness.get('captions', [witness.get('caption')])
        points = []
        if 'point' in witness:
            x, y = witness['point']
            points = [(x+dx, y+dy) for dx,dy in witness.get('probe_offsets', [(0,0)])]
        if robots and witness.get('search_region') and (not points or self.scoped_mode()):
            area=Box(*witness['search_region'])
            mask=self.vision.blue_mask(self.frame('native-ghost-search'),area)
            stride=10
            ranked=[]
            for y in range(8,area.height-8,stride):
                for x in range(8,area.width-8,stride):
                    score=sum(sum(mask[i*area.width+x-4:i*area.width+x+5]) for i in range(y-4,y+5))
                    if score>22: ranked.append((score,x+area.left,y+area.top))
            for _,x,y in sorted(ranked,reverse=True):
                if all(abs(x-a)+abs(y-b)>46 for a,b in points): points.append((x,y))
                if len(points)==8: break
        for point in points:
            self.pointer('move', point)
            self.sleep(.35)
            frame = self.frame('native-placement')
            inspector = Box(*witness.get('inspector', [
                round(frame.bounds.width*.84),round(frame.bounds.height*.15),
                frame.bounds.right,round(frame.bounds.height*.86),
            ]))
            inspected = list(filter(None, captions))
            body_caption = witness.get('body_caption')
            scoped_title = placement_scoped.inspector_title(frame, inspected, inspector) if self.scoped_mode() else None
            labels = self.vision.labels(frame, inspector)
            def visible(text, labels):
                needle = f' {normalized(text)} '
                return any(needle in f' {normalized(label.text)} ' for label in labels)
            def expected_labels(items):
                named = scoped_title or any(visible(name, items) for name in inspected)
                return named and (not body_caption or visible(body_caption, items))
            if not expected_labels(labels):
                labels = self.vision.focused_labels(frame, inspector)
            if not expected_labels(labels):
                continue
            ghost = visible('Ghost', labels)
            if robots and not ghost:
                x,y=point
                crop=Box(*witness.get('ghost_region',[x-8,y-8,x+9,y+9]))
                if blue_ghost(frame,crop)<witness.get('ghost_minimum',.12): continue
            if robots or not ghost:
                return frame
        raise RouteError('The calibrated site did not expose the expected native construction inspector')

    def placement(self, action):
        _, option, search = self.candidate()
        if action == 'hover':
            self.pointer('move', search.box.center)
            self.sleep(.38)
            self.before = self.frame('before-hover')
            self.pointer('move', option.box.center)
            self.sleep(.50)
            self.action = self.frame('action')
            robot_preview = self.case['setup']['build_mode'] == 'robots'
            field = 'robot_hover_region' if robot_preview else 'instant_hover_region'
            field = field if self.fixture.get(field) else 'map_region'
            if robot_preview:
                region = self.read_map_region(field)
                original = self.vision.underlay_coverage(self.before, region)
                preview = self.vision.underlay_coverage(self.action, region)
                minimum = self.fixture.get('placement_preview_minimum', .012)
                # Large previews may render later while the same real hover stays active.
                for _ in range(4):
                    if preview-original >= minimum:
                        break
                    self.sleep(.28)
                    self.action = self.frame('hover-settled')
                    preview = self.vision.underlay_coverage(self.action, region)
                if preview-original < minimum:
                    raise RouteError(f'No blue placement footprint appeared ({original:.1%} → {preview:.1%})')
            else:
                self.assert_map_change(self.before, self.action, field)
            self.pointer('move', search.box.center)
            self.sleep(.42)
            self.after = self.frame('after')
            if robot_preview:
                restored = self.vision.underlay_coverage(self.after, region)
                if abs(restored - original) > max(.01, (preview - original) * .25):
                    raise RouteError(f'Blue placement footprint did not clear ({restored:.1%})')
            else:
                self.assert_map_change(self.before, self.after, field, changed=False)
            titles = [self.title(frame, 'Select Template') for frame in (self.before, self.action, self.after)]
            if not all(titles):
                raise RouteError('The picker closed while its hover was being checked')
            left, top = titles[0].box.left, titles[0].box.top
            if any(abs(item.box.left-left) > 4*self.scale or abs(item.box.top-top) > 4*self.scale
                   for item in titles[1:]):
                raise RouteError('The picker moved during its hover')
            editor = self.panel(self.after, 'Edit Instance')
            if self.scoped_mode():
                if not placement_scoped.draft_row(self.after):
                    raise RouteError('Hover changed the visibly empty template draft')
            else:
                self.require(self.after, 'New template', editor, partial=True)
                if self.label(self.after, self.name, editor):
                    raise RouteError('Hover created an active placement')
            if robot_preview:
                self.witness(f'Blue footprint coverage was {original:.1%}, {preview:.1%}, {restored:.1%}. The picker stayed in place and the draft stayed empty.')
            else:
                self.witness('Native preview artwork appeared and cleared. The picker stayed in place and the draft stayed empty.')
            return

        chosen = self.choose(option)
        if action == 'pick':
            self.action = self.frame('action')
            self.witness(f'The picker closed and the Add a Template draft shows {self.name}.')
            return
        if action == 'cancel':
            self.empty_composition(self.before)
            key = 'cancel_preview_region' if self.fixture.get('cancel_preview_region') else 'robot_hover_region'
            region = self.read_map_region(key)
            original = self.vision.underlay_coverage(self.before, region)
            self.sleep(.28)
            self.action = self.frame('action')
            staged = self.vision.underlay_coverage(self.action, region)
            if staged-original < self.fixture.get('placement_preview_minimum', .012):
                raise RouteError('The calibrated map crop has no visible draft to cancel')
            self.close('Add a Template')
            self.after = self.frame('after')
            self.expect_closed(self.after, 'Add a Template')
            self.expect_closed(self.after, 'Select Template')
            self.empty_composition(self.after)
            restored = self.vision.underlay_coverage(self.after, region)
            if abs(restored-original) > max(.005,(staged-original)*.25):
                raise RouteError('The draft map preview did not clear on cancel')
            self.witness('Cancel closed the draft, cleared its visible preview and preserved the starting composition.')
            return
        at_origin = action == 'confirm' and self.fixture.get('confirm_cell_origin')
        placement = chosen if at_origin else self.open_custom()
        panel = self.panel(placement, 'Add a Template')
        if action == 'rotate-preview':
            self.empty_composition(self.before)
            mode = self.scoped_mode()
            scoped_rotation = mode and 'Custom position' in placement_scoped.DIALOGS[mode]
            if scoped_rotation:
                self.scoped_dialog('Custom position')
                _, selected_angle = self.scoped_dialog('0° selected')
            else:
                custom_control = self.require(placement,'Custom',panel)
            self.before = self.frame('before-rotation')
            field = 'rotation_preview_region' if self.fixture.get('rotation_preview_region') else 'map_region'
            region = self.read_map_region(field)
            original = self.vision.blue_mask(self.before,region)
            if sum(original) / len(original) < .012:
                raise RouteError('Custom 0° has no visible placement footprint')
            if scoped_rotation:
                rotation_x, rotation_y = selected_angle.box.center
            else:
                x,y=custom_control.box.center
                rotation_x, rotation_y = x-round(43*self.scale), y+round(28*self.scale)
            self.pointer('click', (rotation_x, rotation_y))
            options = Box(rotation_x-round(75*self.scale), rotation_y+round(13*self.scale),
                          rotation_x+round(77*self.scale), rotation_y+round(141*self.scale))
            if scoped_rotation:
                _, angle = self.scoped_dialog('90° option')
                self.pointer('click', angle.box.center)
                self.action, _ = self.scoped_dialog('90° selected')
            else:
                self.click_label('90°', options, focused=True)
                self.action = self.frame('action')
            if not scoped_rotation and not self.label(self.action, 'Rotation 90°', panel, partial=True):
                selected_rotation = Box(panel.left, rotation_y-round(14*self.scale),
                                        rotation_x+round(32*self.scale), rotation_y+round(14*self.scale))
                self.focus_control(self.action, 'Rotation', selected_rotation)
                self.focus_control(self.action, '90°', selected_rotation)
            rotated = self.vision.blue_mask(self.action,region)
            if sum(rotated) / len(rotated) < .012 or sum(a!=b for a,b in zip(original,rotated)) < .15*sum(original):
                raise RouteError('90° did not change the visible placement footprint')
            self.close('Add a Template')
            self.after = self.frame('after')
            self.expect_closed(self.after, 'Add a Template')
            self.empty_composition(self.after)
            if self.vision.underlay_coverage(self.after,region) > .01:
                raise RouteError('The rotated preview survived cancellation')
            self.witness('The visible 90-degree rotation changed the map preview. Cancel cleared it and preserved the starting composition.')
            return
        position = self.fixture.get('placement_point')
        if action != 'confirm' or not (position or at_origin):
            raise RouteError('A confirmed placement needs the calibrated legal map point from its fixture')
        if not self.fixture.get('construction_witness'):
            raise RouteError('Calibrate a native construction witness before confirming')
        if at_origin:
            if self.scoped_mode():
                self.scoped_dialog('Cell origin', enabled=True)
                self.action, add = self.scoped_dialog('Add Template', enabled=True)
                self.pointer('click', add.box.center)
            else:
                self.focus_control(placement, 'Cell origin', panel)
                self.action = self.frame('action')
                self.click_label('Add Template', panel, focused=True)
        else:
            if self.scoped_mode() and 'Place freely' in placement_scoped.DIALOGS[self.scoped_mode()]:
                _, free = self.scoped_dialog('Place freely', enabled=True)
                self.pointer('click', free.box.center)
            else:
                self.click_label('Place freely', panel)
            self.action = self.frame('action')
            if self.case['setup']['build_mode'] == 'robots':
                x, y = position
                self.desktop.push(('drag', x - 3, y - 3, x + 3, y + 3))
            else:
                self.pointer('click', position)
        for _ in range(12):
            self.sleep(.30)
            updated = self.frame()
            try:
                self.expect_closed(updated, 'Add a Template')
                self.named_row(updated, self.panel(updated, 'Edit Instance'))
            except RouteError:
                continue
            break
        else:
            raise RouteError(f'{self.name} did not become a committed placement after the map input')
        self.after = self.native_placement()
        self.expect_closed(self.after, 'Add a Template')
        self.named_row(self.after, self.panel(self.after, 'Edit Instance'))
        self.witness(f'The placement panel closed, the committed {self.name} row appeared, and native construction was visible.')

    def instant_remove_scoped(self):
        glyphs = self.fixture.get('removal_target_glyphs', {})
        frame = self.frame()
        editor = scoped_text.control(frame.path, 'editor-heading')
        if not editor:
            status = scoped_text.control(frame.path, 'instance-status')
            if not status:
                raise RouteError('The scoped Edit instance status control was not visible')
            self.pointer('click', scoped_text.point(status))
            self.sleep(.22)
            frame = self.frame()
            editor = scoped_text.control(frame.path, 'editor-heading')
        row = scoped_text.removal_row(frame.path, self.name, glyphs)
        if not editor or not row or not scoped_text.control(frame.path, 'origin-row'):
            raise RouteError(f'The exact committed {self.name} row was not visible in Edit Instance')
        if scoped_text.control(frame.path, 'remove-dialog'):
            raise RouteError('A Remove prompt was already visible before the case action')
        self.before = self.frame('before-removal')
        self.pointer('move', (1904, scoped_text.point(row)[1]))
        self.sleep(.45)
        hovered = self.frame('remove-icon-hover')
        remove_icon = scoped_text.remove_icon(hovered.path, row, editor)
        if not remove_icon:
            raise RouteError(f'The Remove icon for {self.name} did not visibly highlight')
        self.pointer('click', remove_icon)
        self.sleep(.25)
        self.action = self.frame('action')
        title = scoped_text.control(self.action.path, 'remove-dialog')
        remove = scoped_text.removal_prompt(self.action.path, title, self.name, glyphs) if title else None
        if not remove:
            raise RouteError(f'The exact Remove question and button for {self.name} were not visible')
        self.pointer('click', scoped_text.point(remove))
        for _ in range(8):
            self.sleep(.35)
            settled = self.frame('removal-settled')
            add = scoped_text.control(settled.path, 'next-add-button')
            if (add and scoped_text.control(settled.path, 'editor-heading')
                    and scoped_text.control(settled.path, 'origin-row')
                    and not scoped_text.control(settled.path, 'remove-dialog')
                    and not scoped_text.removal_row(settled.path, self.name, glyphs)):
                break
        else:
            raise RouteError(f'The Remove prompt or the committed {self.name} row remained visible')
        self.pointer('click', scoped_text.point(add))
        self.sleep(.30)
        self.after = self.frame('next-control')
        if (not scoped_text.control(self.after.path, 'next-add-dialog')
                or not scoped_text.control(self.after.path, 'next-add-picker')):
            raise RouteError('The next Add a Template action did not open its template selector')
        self.witness(f'The exact {self.name} prompt closed and reference disappeared. The next Add a Template action opened with Click to select visible.')

    def click_placement_details(self, region):
        if self.scoped_mode() != 'robots':
            self.click_label('Placement', region, focused=True)
            return
        for _ in range(5):
            button = placement_scoped.placement_button(self.frame())
            if button:
                self.pointer('click', button.box.center)
                return
            self.sleep(.22)
        raise RouteError('The visible Placement button was not found within Patches')

    def offset_caption(self, frame, name, region):
        if self.scoped_mode() == 'robots':
            label = placement_scoped.offset_caption(frame, name)
            if label:
                return label
        return self.focus_control(frame, name, region)

    def cancel_exact_removal(self, row):
        center = row.box.center[1]
        first_row = 798 <= center <= 804
        if not first_row and not 829 <= center <= 836:
            raise RouteError('The removal cross is outside the calibrated committed rows')
        cross_y = 800 if first_row else 832
        self.pointer('move', (1904, cross_y))
        self.sleep(.45)
        hovered = self.frame('remove-icon-hover')
        header = scoped_text.control(hovered.path, 'editor-heading')
        row_bounds = dict(x=row.box.left, y=cross_y, width=row.box.width, height=0)
        icon = scoped_text.remove_icon(hovered.path, row_bounds, header, first_row=first_row,
                                       minimum_amber=44) if header else None
        if not icon:
            raise RouteError(f'The exact {self.name} Remove cross did not visually highlight')
        self.pointer('click', icon)
        self.action, _ = self.wait_title('Remove Template?')
        prompt = scoped_text.control(self.action.path, 'remove-dialog')
        glyphs = self.fixture.get('removal_target_glyphs', {})
        cancel = scoped_text.removal_prompt(self.action.path, prompt, self.name, glyphs, cancel=True) if prompt else None
        if not cancel:
            raise RouteError(f'The exact {self.name} removal question and Cancel button were not visible')
        self.pointer('click', scoped_text.point(cancel))

    def existing(self, action):
        if (action == 'remove-confirm' and self.case['setup']['build_mode'] == 'instant'
                and self.fixture.get('instant_remove_scoped_ocr')):
            self.instant_remove_scoped()
            return
        frame, panel = self.editor()
        row = self.named_row(frame, panel)
        if action == 'reopen':
            self.before = frame
            first_icon = self.reference_icon(panel,row)
            self.close('Edit Instance')
            self.action = self.frame('action')
            self.expect_closed(self.action, 'Edit Instance')
            after, panel = self.editor()
            same = self.named_row(after, panel)
            self.verify_reference_icon(frame,after,first_icon,self.reference_icon(panel,same))
            self.after = after
            self.witness(f'The editor closed and reopened with the committed {self.name} name and matching icon.')
            return
        if action.startswith('remove-'):
            canceled = action == 'remove-cancel'
            site = self.fixture.get('removal_cancel_witness')
            if canceled:
                if not site or not {'point','caption','inspector','region'} <= set(site):
                    raise RouteError('Calibrate the visible native placement and map region before removing or canceling')
                if site.get('focus_committed_reference'):
                    self.focus_committed_reference()
                    frame,panel = self.editor()
                    row = self.named_row(frame,panel)
                original_order = self.reference_order(frame,panel)
                region = Box(*site['region'])
                if not region.contains(*site['point']):
                    raise RouteError('The removal-cancel map region must contain the observed native target')
                self.before, point = self.removal_site(site, 'native-before-removal')
            if canceled and self.scoped_mode() == 'robots':
                self.cancel_exact_removal(row)
            else:
                self.click_tooltip((round(panel.right - 21 * self.scale), row.box.center[1]),
                                   'Remove ' + self.name, (-8, -14, 0, 8))
                shown, _ = self.wait_title('Remove Template?')
                prompt = self.panel(shown, 'Remove Template?')
                if not self.label(shown, self.name, prompt, partial=True):
                    question = Box(prompt.left, prompt.top+round(25*self.scale),
                                   prompt.right, prompt.top+round(76*self.scale))
                    self.focus_control(shown, f'Remove {self.name} from this instance?', question)
                self.action = self.frame('action')
                self.click_label('Cancel' if canceled else 'Remove', prompt, focused=True)
            self.sleep(.65)
            self.after = self.frame('after')
            self.expect_closed(self.after, 'Remove Template?')
            editor = self.panel(self.after, 'Edit Instance')
            target_row = Box(editor.left, row.box.top-round(15*self.scale), editor.right,
                             row.box.bottom+round(15*self.scale))
            if canceled and self.scoped_mode() == 'robots':
                remaining = placement_scoped.sidebar_row(self.after, self.name)
            else:
                remaining = self.label(self.after, self.name, target_row, partial=True)
            if not remaining and not (canceled and self.scoped_mode() == 'robots'):
                needle = normalized(self.name)
                matches = [label for label in self.vision.focused_labels(self.after, target_row)
                           if f' {needle} ' in f' {normalized(label.text)} ']
                if len(matches) == 1:
                    remaining = matches[0]
            if bool(remaining) != canceled:
                raise RouteError('The visible placement row disagrees with the removal action')
            if canceled:
                self.after, _ = self.removal_site(site, 'after', point)
                if self.reference_order(self.after,self.panel(self.after,'Edit Instance')) != original_order:
                    raise RouteError('Cancel changed the original reference order')
                red_change = abs(self.deconstruction_pixels(self.before,region)-self.deconstruction_pixels(self.after,region))
                preview_change = abs(self.vision.underlay_coverage(self.before,region)-self.vision.underlay_coverage(self.after,region))
                if (red_change > 12 or preview_change > .006 or
                        not self.unchanged_native_footprint(self.before,self.after,region,site)):
                    raise RouteError('Cancel changed the measured native footprint, preview or deconstruction marks')
            else:
                self.click_label('Add a Template', self.panel(self.after, 'Edit Instance'), focused=True)
                self.wait_title('Add a Template')
                self.after = self.frame('next-control')
            self.witness('The prompt closed; the row, selected native body and map markings stayed unchanged.' if canceled else
                         'The prompt closed, the row disappeared, and Add a Template opened at the next click.')
            return
        starting_order = self.reference_order(frame, panel)
        self.pointer('click', row.box.center)
        patches, _ = self.wait_title('Patches')
        patch_panel = self.panel(patches, 'Patches')
        patch_heading = Box(patch_panel.left, patch_panel.top, patch_panel.right,
                            patch_panel.top+round(74*self.scale))
        self.click_placement_details(patch_heading)
        dialog, placement_title = self.wait_title('Edit placement')
        fields = self.panel(dialog, 'Edit placement')
        field_rows = Box(fields.left, fields.top, fields.right, fields.top+round(137*self.scale))
        horizontal = self.offset_caption(dialog, 'Horizontal offset', field_rows)
        vertical = self.offset_caption(dialog, 'Vertical offset', field_rows)
        if action == 'move-cancel':
            field = self.fixture.get('horizontal_offset_point') or (
                horizontal.box.right + round(47*self.scale), horizontal.box.center[1])
            if not field or not fields.contains(*field):
                raise RouteError('The fixture needs the on-screen horizontal offset text field')
            region = self.read_map_region('move_preview_region' if self.fixture.get('move_preview_region') else 'map_region')
            original = self.vision.underlay_coverage(dialog,region)
            self.before = dialog
            self.pointer('click', field)
            self.desktop.push(('key','cmd+a'))
            self.desktop.type_text(str(self.fixture.get('unapplied_horizontal_offset', 8)))
        self.action = self.frame('action')
        if action == 'read-details':
            self.verify_position_fields(self.action, fields, (horizontal,vertical))
        if action == 'move-cancel':
            title_region = Box(fields.left, fields.top, fields.right, fields.top+round(38*self.scale))
            staged_title = self.title(self.action, 'Edit placement') if self.scoped_mode() else self.focus_control(self.action, 'Edit placement', title_region)
            if not staged_title:
                raise RouteError('The placement dialog disappeared while editing the offset')
            if any(abs(left-right) > round(4*self.scale)
                   for left, right in zip(placement_title.box.center, staged_title.box.center)):
                raise RouteError('Changing the offset moved the placement dialog')
            staged = self.vision.underlay_coverage(self.action,region)
            if staged - original < .012:
                raise RouteError('The edited offset did not show a visible move footprint')
        self.close('Edit placement', offsets=(0,-8,-18,-25,8))
        closed = self.frame('placement-closed')
        self.expect_closed(closed, 'Edit placement')
        if action == 'move-cancel':
            if abs(self.vision.underlay_coverage(closed,region) - original) > .01:
                raise RouteError('Cancel did not clear the staged placement footprint')
            saved_value = Box(horizontal.box.right + round(5*self.scale),
                              horizontal.box.top - round(4*self.scale),
                              horizontal.box.right + round(61*self.scale),
                              horizontal.box.bottom + round(4*self.scale))
            self.click_placement_details(patch_heading)
            reopened, _ = self.wait_title('Edit placement')
            self.offset_caption(reopened, 'Horizontal offset', field_rows)
            if self.vision.difference(self.before,reopened,saved_value) > 4:
                raise RouteError('Reopening the editor did not restore the original offset field')
            self.close('Edit placement', offsets=(0,-8,-18,-25,8))
        self.close('Patches')
        self.after = self.frame('after')
        if self.reference_order(self.after, self.panel(self.after, 'Edit Instance')) != starting_order:
            raise RouteError('The original reference order or pending reorder control changed')
        if action == 'move-cancel':
            self.witness(f'The offset changed the visible draft. Cancel cleared it and preserved the saved offsets and original order of {self.name}.')
        else:
            self.witness(f'The reference displayed its saved offsets and the placement dialog closed while keeping {self.name} and its original order.')

    def run(self):
        action = self.case['action']
        if self.fixture.get('reveal_map_before_preview'):
            self.ensure_editor()
            self.frame('map-editor-scouted')
        self.before = self.frame('before')
        if action in {'pick', 'hover', 'cancel', 'confirm', 'rotate-preview'}:
            self.placement(action)
        elif action in {'remove-cancel', 'remove-confirm', 'reopen', 'read-details', 'move-cancel'}:
            self.existing(action)
        else:
            raise RouteError(f'Unknown placement action {action!r}')
        self.evidence()
        return {'checks': self.checks, 'captures': {role: Path(getattr(self, role).path)
                                                    for role in ('before', 'action', 'after')}}


def run_placement_case(desktop, case, fixture, vision=None):
    return PlacementRoute(desktop, case, fixture, vision).run()
