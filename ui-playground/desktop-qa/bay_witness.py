"""Native slot checks using calibrated positions of distinct authored entities."""

import math

from library_routes import Box, RouteError, normalized
from native_text import has_indicator, read_caption


def red_pixels(vision, frame, region):
    colors = iter(vision.pixels(frame, region))
    return sum(r >= 136 and r >= g + 60 and r >= b + 56
               for r, g, b in zip(colors, colors, colors))


def scene_edges(vision, frame, region):
    colors = iter(vision.pixels(frame, region))
    gray = [r + 2*g + b for r, g, b in zip(colors, colors, colors)]
    width, height = region.width, region.height
    return [gray[(y+dy)*width+x+dx] - gray[y*width+x]
            for y in range(height-1) for x in range(width-1)
            for dx, dy in ((1, 0), (0, 1))]


class NativeSlotWitness:
    def __init__(self, route, slot, prior, choice):
        self.route = route
        self.prior, self.choice = prior, choice
        calibration = route.fixture.get('native_slot_witnesses', {})
        mode = 'focused' if choice else 'original'
        self.scene = calibration.get(mode, {}).get(str(slot), {})
        if not self.scene.get('measured'):
            raise RouteError(f'Calibrate the exact {mode} native inspection sites for Slot {slot} on Mini before scoring')
        self.registration = Box(*self.scene['registration_region'])
        self.inspector = Box(*self.scene['inspector_region'])
        self.sites = {int(value): site for value, site in self.scene['sites'].items()
                      if int(value) in {prior, choice}}
        if set(self.sites) != ({prior, choice}-{0}):
            raise RouteError(f'Missing a native component witness for Slot {slot}')
        self.reference = None

    def verify_camera(self, frame):
        current = scene_edges(self.route.vision, frame, self.registration)
        current_energy = sum(edge*edge for edge in current)
        if current_energy < 35000:
            raise RouteError('The native slot camera registration region lacks stable visible detail')
        if self.reference is None:
            self.reference = current, current_energy
            return
        original, original_energy = self.reference
        similarity = sum(a*b for a, b in zip(original, current)) / math.sqrt(original_energy*current_energy)
        if similarity < self.scene.get('minimum_camera_similarity', .88):
            raise RouteError(f'The map did not retain the calibrated native camera ({similarity:.2f})')

    def state(self, frame, site):
        text = normalized(site['caption'])
        if self.route.fixture.get('bay_scoped_ocr'):
            headers = ((1722, 482, 1917, 507), (1722, 422, 1917, 451))
            if any(read_caption(frame.path, bounds, site['caption'], inspector=True) for bounds in headers):
                if site.get('presence_only'):
                    return 'visible'
                region = (self.inspector.left, self.inspector.top, self.inspector.right, self.inspector.bottom)
                return 'ghost' if has_indicator(frame.path, region, 'Ghost') else 'body'
        observed = [normalized(label.text) for label in self.route.vision.focused_labels(frame, self.inspector)]
        title = any(f' {text} ' in f' {name} ' for name in observed)
        ghost = any('ghost' in name.split() for name in observed)
        if title and site.get('presence_only'):
            return 'visible'
        return 'ghost' if title and ghost else 'body' if title else 'absent'

    def snapshot(self, phase):
        result = {}
        self.site_frames = {}
        for value, site in self.sites.items():
            point = tuple(site['point'])
            self.route.pointer('move', point)
            self.route.sleep(.25)
            frame = self.route.frame(f'native-slot-{phase}-{value}')
            self.verify_camera(frame)
            editor = self.route.panel(frame, 'Edit Instance')
            # panel() extends to the screenshot bottom; only its first 300 logical pixels are GUI.
            ui = Box(editor.left-5, editor.top-5, editor.right+5,
                     editor.top+round(315*self.route.scale))
            if ui.contains(*point):
                raise RouteError(f'The calibrated native Slot site is covered by the Editor at {point}')
            marker = red_pixels(self.route.vision, frame, Box(*site['mark_region']))
            result[value] = self.state(frame, site), marker
            self.site_frames[value] = frame
        return result

    def baseline(self):
        states = self.snapshot('before-selection')
        for value, (state, _) in states.items():
            if (state != 'absent') != (value == self.prior):
                caption = self.sites[value]['caption']
                raise RouteError(f'Unexpected native baseline at the calibrated {value} {caption} site: {state}')
        return states

    def staged(self, baseline):
        staged = self.snapshot('draft-open')
        for value, (original, red) in baseline.items():
            current, marked = staged[value]
            if (current != original and (original, current) != ('ghost', 'body')) or marked-red >= self.mark_minimum(value):
                raise RouteError(f'Native work changed at the calibrated {value} site before Apply')
        scopes = ', '.join(f'{value} {state}' for value, (state, _) in staged.items())
        self.route.witness(f'With Apply still visible, the original native sites retained their prior work ({scopes}).')

    def mark_minimum(self, value):
        return self.sites[value].get('minimum_new_red_pixels', 10)

    def applied(self, baseline, frames):
        for frame in frames:
            self.verify_camera(frame)
        if self.prior:
            previous_site = self.sites[self.prior]
            region = Box(*previous_site['mark_region'])
            for frame in frames:
                change = red_pixels(self.route.vision, frame, region)-baseline[self.prior][1]
                if change >= self.mark_minimum(self.prior):
                    self.route.witness(f'A new native removal mark appeared over the prior {previous_site["caption"]} ({change:+d} red pixels).')
                    return frame
        for attempt in range(3):
            if attempt:
                self.route.sleep(.35)
            settled = self.snapshot(f'after-apply-{attempt+1}')
            if self.choice and settled[self.choice][0] != 'absent':
                state = settled[self.choice][0]
                caption = self.sites[self.choice]['caption']
                if state == 'visible':
                    self.route.witness(f'The native inspector identified the new authored {caption} at the calibrated slot site.')
                else:
                    self.route.witness(f'The new authored {caption} appeared as a native {state} at the calibrated slot site.')
                return self.site_frames[self.choice]
            if self.prior and settled[self.prior][0] == 'absent':
                caption = self.sites[self.prior]['caption']
                self.route.witness(f'The prior native {caption} disappeared at the calibrated slot site after Apply.')
                return self.site_frames[self.prior]
        raise RouteError('No new native entity, retired entity, or localized removal mark was visible after Apply')
