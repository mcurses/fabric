"""Native Factorio gestures with screenshot-only verification on the Mini."""

from math import isfinite, sqrt
from pathlib import Path
import subprocess

from bay_witness import scene_edges
from library_routes import Box, LibraryRoute, RouteError
from native_text import has_indicator, read_caption, recovery_caption, recovery_slot_empty

BUILD_ACTIONS = {'place', 'ghost'}
PLANNER_ACTIONS = {'remove', 'cancel-remove', 'finish-remove', 'cancel-ghost'}
DIRECTIONAL = {
    'arithmetic-combinator', 'bulk-inserter', 'curved-rail-a', 'curved-rail-b',
    'decider-combinator', 'elevated-straight-rail', 'rail-chain-signal', 'rail-signal',
    'straight-rail', 'train-stop', 'turbo-transport-belt', 'turbo-underground-belt',
}
INITIAL_STATES = {'place': 'empty', 'ghost': 'empty', 'cancel-ghost': 'ghost',
                  'remove': 'body', 'cancel-remove': 'marked', 'finish-remove': 'body'}


def manifest_station(case, prepared):
    if case['family'] != 'native-entities' or case['action'] not in BUILD_ACTIONS | PLANNER_ACTIONS:
        raise RouteError(f'Unsupported native case {case["case_id"]}')
    rows = [row for row in prepared['fixtures'] if row['family'] == case['family'] and row['setup'] == case['setup']]
    focused = [row for row in rows if row.get('case_id') == case['case_id']]
    rows = focused or [row for row in rows if 'case_id' not in row]
    if len(rows) != 1:
        raise RouteError(f'Missing unique starting save for {case["case_id"]}')
    row = rows[0]
    plan = row['observed']['plan']
    stations = [station for station in plan['stations'] if station['case_id'] == case['case_id']]
    if len(stations) != 1 or stations[0]['action'] != case['action'] or plan['prototype'] != case['target']:
        raise RouteError(f'The saved station does not identify {case["case_id"]}')
    station = stations[0]
    expected_workers = 8 if case['action'] == 'finish-remove' else 0
    if station['state'] != INITIAL_STATES[case['action']] or station['available_robots'] != expected_workers:
        raise RouteError('The pinned station has the wrong starting entity or robot state')
    return row, plan, station


def calibrated_native_fixture(case, prepared, playfield, display_scale, *, camera_position,
                              pixels_per_tile, camera_pixel=None, calibration=None):
    """Map the pinned station into an already focused desktop screenshot."""
    row, plan, station = manifest_station(case, prepared)
    world = Box(*playfield)
    origin = camera_pixel or world.center
    scale = float(pixels_per_tile)
    if not isfinite(scale) or scale < 6 or not world.contains(*origin):
        raise RouteError('Calibrate the visible native-world viewport before running the route')

    def project(position):
        return (round(origin[0] + (position['x'] - camera_position['x']) * scale),
                round(origin[1] + (position['y'] - camera_position['y']) * scale))

    target = project(station['position'])
    neighbor = project(station['neighbor']['position'])
    if not world.contains(*target) or not world.contains(*neighbor):
        raise RouteError('The target and protected neighbor must both be inside the visible playfield')
    fixture = {
        'case_id': case['case_id'], 'fixture_save_sha256': row['sha256'], 'station': station,
        'display_scale': display_scale, 'pixels_per_tile': scale, 'playfield': playfield,
        'target_point': target, 'neighbor_point': neighbor, 'item': plan['item'],
        'quickbar_key': str(plan['quickbar_slot']), 'park_point': (world.left + 8, world.top + 8),
    }
    for source, key in [('stock', 'stock_point'), ('robot_storage', 'recovery_point')]:
        if source in station:
            position = project(station[source]['position'])
            if world.contains(*position):
                fixture[key] = position
    fixture['rail_anchor_points'] = [project(anchor['entity']['position'])
                                     for anchor in station['rail_plan_anchors']]
    calibration = calibration or {}
    immutable = {'case_id', 'fixture_save_sha256', 'station', 'item', 'quickbar_key'}
    if immutable.intersection(calibration):
        raise RouteError('Calibration cannot override the pinned fixture identity or contents')
    fixture.update(calibration)
    return fixture


def bind_native_view(case, manifest, view):
    row, _, station = manifest_station(case, manifest)
    if not isinstance(view, dict):
        raise RouteError('The native desktop adapter must return its calibrated viewport')
    if 'station' in view:
        if (view.get('case_id') != case['case_id'] or view.get('fixture_save_sha256') != row['sha256']
                or view['station'] != station):
            raise RouteError('The native desktop view does not match the pinned case and starting fixture')
        return view
    fields = ('playfield', 'display_scale', 'camera_position', 'pixels_per_tile')
    missing = [field for field in fields if field not in view]
    if missing:
        raise RouteError('The native desktop adapter must calibrate ' + ', '.join(missing))
    try:
        return calibrated_native_fixture(
            case, manifest, view['playfield'], view['display_scale'],
            camera_position=view['camera_position'], pixels_per_tile=view['pixels_per_tile'],
            camera_pixel=view.get('camera_pixel'), calibration=view.get('calibration'),
        )
    except (KeyError, TypeError, ValueError) as error:
        raise RouteError(f'The native viewport calibration is invalid: {error}') from error


def rgb(frame, region):
    if region.clip(frame.bounds) != region:
        raise RouteError('The evidence crop leaves the captured window')
    values = subprocess.check_output(['magick', str(frame.path), '-crop', region.geometry(), '+repage',
                                      '-colorspace', 'sRGB', '-depth', '8', 'rgb:-'], timeout=10)
    if len(values) != 3 * region.width * region.height:
        raise RouteError('Could not read the calibrated RGB screenshot crop')
    return values


def red_marker(frame, region, maximum_green_fraction=1):
    colors = iter(rgb(frame, region))
    return sum(r >= 140 and r >= g + 55 and r >= b + 55 and g <= r * maximum_green_fraction
               for r, g, b in zip(colors, colors, colors))


def green_arrow(frame, region):
    colors = iter(rgb(frame, region))
    return sum(g >= 135 and g >= r + 45 and g >= b + 45 for r, g, b in zip(colors, colors, colors))


def clear_rail_preview(frame, baseline, region):
    current = zip(*(iter(rgb(frame, region)),) * 3)
    previous = zip(*(iter(rgb(baseline, region)),) * 3)
    columns = set()
    green = red = 0
    for index, ((r, g, b), (old_r, old_g, old_b)) in enumerate(zip(current, previous)):
        if abs(r - old_r) + abs(g - old_g) + abs(b - old_b) < 35:
            continue
        if g >= 85 and g >= r + 26 and g >= b + 26:
            green += 1
            columns.add(index % region.width)
        if r >= 140 and r >= g + 55 and r >= b + 55:
            red += 1
    area = region.width * region.height
    return green / area >= .10 and len(columns) >= region.width * .5 and red / area <= .04


def blue_ghost(frame, region):
    colors = iter(rgb(frame, region))
    blue = sum(b >= 78 and b >= r + 26 and g >= r + 12 for r, g, b in zip(colors, colors, colors))
    return blue / (region.width * region.height)


def orientation_score(frame, region, expected, empty, reference_region):
    """Compare pixels changed by an independently pictured real target sprite."""
    if (region.width, region.height) != (reference_region.width, reference_region.height):
        raise RouteError('Orientation calibration uses a different zoom or crop size')
    actual, positive, ground = rgb(frame, region), rgb(expected, reference_region), rgb(empty, reference_region)
    errors, background = [], []
    for index in range(0, len(actual), 3):
        if sum(abs(p - e) for p, e in zip(positive[index:index + 3], ground[index:index + 3])) >= 65:
            errors.append(sum(abs(a - p) for a, p in zip(actual[index:index + 3], positive[index:index + 3])))
            background.append(sum(abs(a - e) for a, e in zip(actual[index:index + 3], ground[index:index + 3])))
    if len(errors) < 12:
        raise RouteError('Orientation references do not isolate a visible target sprite')
    return sum(errors) / (3 * len(errors)), sum(background) / (3 * len(errors))


class NativeRoute(LibraryRoute):
    def __init__(self, desktop, case, fixture, vision=None, sleep=None):
        super().__init__(desktop, case, fixture, vision, **({'sleep': sleep} if sleep is not None else {}))
        if fixture.get('case_id') != case['case_id']:
            raise RouteError('Camera calibration must match this canonical case')
        self.station = fixture['station']
        self.scoped_ocr = bool(fixture.get('native_scoped_ocr'))
        if self.scoped_ocr and 'native_inspector_title_region' not in fixture:
            raise RouteError('Calibrate the native inspector heading before using scoped recognition')
        self.world = Box(*fixture['playfield'])
        self.target = self.world_point('target_point')
        self.target_hit = self.entity_hit('target_hit_point', self.target)
        self.selection_hit = self.entity_hit('selection_hit_point', self.target_hit)
        self.neighbor = self.world_point('neighbor_point')
        self.park = self.world_point('park_point')
        px = fixture['pixels_per_tile']
        self.target_region = self.region('target_region', self.target_hit, round(px * 1.1))
        self.mark_region = Box(*fixture['mark_region']) if 'mark_region' in fixture else self.target_region
        if self.mark_region.clip(self.world) != self.mark_region or min(self.mark_region.width, self.mark_region.height) <= 0:
            raise RouteError('The demolition mark crop must stay inside the visible playfield')
        self.protected_regions = [Box(*bounds) for bounds in fixture.get('protected_removal_regions', ())]
        if any(region.clip(self.world) != region or min(region.width, region.height) <= 0
               for region in self.protected_regions):
            raise RouteError('Protected demolition check crops must stay inside the visible playfield')
        goal_bounds = fixture.get('rail_goal_preview_region')
        self.rail_goal_region = Box(*goal_bounds) if goal_bounds else None
        if self.rail_goal_region and (self.rail_goal_region.clip(self.world) != self.rail_goal_region
                                     or min(self.rail_goal_region.width, self.rail_goal_region.height) <= 0):
            raise RouteError('The rail route preview crop must stay inside the visible playfield')
        self.neighbor_region = self.region('neighbor_region', fixture['neighbor_point'], round(px * .55))
        self.named = self.friendly(case['target'])
        self.neighbor_name = self.friendly(self.station['neighbor']['name'])
        self.rail_neighbors = []
        for point, anchor in zip(fixture.get('rail_anchor_points', ()), self.station['rail_plan_anchors']):
            if self.world.contains(*point) and not self.target_region.contains(*point):
                self.rail_neighbors.append((point, self.friendly(anchor['entity']['name'])))

    def friendly(self, name):
        return self.fixture.get('labels', {}).get(name, name.replace('-', ' '))

    def world_point(self, field):
        raw = self.fixture.get(field)
        if not raw or len(raw) != 2 or not self.world.contains(*raw):
            raise RouteError(f'{field} must be calibrated to the visible game world')
        return tuple(raw)

    def region(self, field, center, radius):
        x, y = center
        box = Box(*self.fixture[field]) if field in self.fixture else Box(x - radius, y - radius, x + radius, y + radius)
        if box.clip(self.world) != box or not box.contains(x, y):
            raise RouteError(f'{field} must enclose its site without crossing the visible playfield')
        return box

    def tooltip_area(self, frame):
        return Box(*self.fixture.get('native_tooltip_region', (
            round(frame.bounds.width * .69), 0, frame.bounds.right, frame.bounds.bottom,
        )))

    def native_caption(self, frame, text, region, inspector=False):
        if self.scoped_ocr:
            bounds = region.clip(frame.bounds)
            return read_caption(frame.path, (bounds.left, bounds.top, bounds.right, bounds.bottom),
                                text, inspector=inspector)
        return (self.label(frame, text, region, partial=True)
                or self.label(frame, text, region, partial=True, block=True))

    def observe(self, point, name, *, state='body', label=None):
        for attempt in range(3):
            if attempt:
                self.pointer('move', (point[0] + (-3 if attempt == 1 else 3), point[1]))
                self.sleep(.10)
            self.pointer('move', point)
            self.sleep(self.fixture.get('tooltip_delay', .28))
            visible = self.frame(label if attempt == 0 else None)
            region = self.tooltip_area(visible)
            title = self.fixture.get('ghost_title', name) if state == 'ghost' else name
            title_region = self.fixture.get('native_inspector_title_region')
            if self.scoped_ocr:
                heading = Box(*title_region)
                identity = self.native_caption(visible, title, heading, inspector=True)
                # The calibrated site crop distinguishes the ghost sprite from its body.
                # An entity inspection has no fixed "Ghost" subtitle for every prototype.
                ghost = identity and point != self.target_hit and has_indicator(
                    visible.path, (region.left, region.top, region.right, region.bottom),
                    self.fixture.get('ghost_indicator', 'Ghost'))
            else:
                identity = self.label(visible, title, region, partial=True)
                if not identity and title_region:
                    identity = self.label(visible, title, Box(*title_region), partial=True, block=True)
                ghost = self.label(visible, self.fixture.get('ghost_indicator', 'Ghost'), region, partial=True)
            if not ghost and point == self.target_hit and (identity or (self.scoped_ocr and state=='absent')):
                crop = self.region('ghost_region', self.target_hit, round(self.fixture['pixels_per_tile'] * .52))
                ghost = blue_ghost(visible, crop) >= self.fixture.get('ghost_minimum_coverage', .12)
            if state == 'absent':
                if not (identity or ghost):
                    return visible
            elif identity and (state == 'ghost') == bool(ghost):
                return visible
        if state == 'absent':
            raise RouteError(f'{name} remains visible at the tested point')
        raise RouteError(f'Expected the visible {name} {state} inspector at the calibrated point')

    def parked(self, label=None):
        self.pointer('move', self.park)
        self.sleep(.16)
        return self.frame(label)

    def clear_held_tool(self):
        self.pointer('move', self.park)
        self.sleep(.12)
        self.key('q')
        if self.station['interaction'] == 'rail-planner' and self.case['action'] in BUILD_ACTIONS:
            self.sleep(.12)
            self.key('q')

    def mod_pointer(self, kind, coordinates, modifier):
        # Driver owns Quartz modifiers. Ordinary click/drag tuples are unchanged.
        self.desktop.push((kind, *coordinates, modifier))

    def check_readiness(self, action):
        # Check required visual calibrations before the first mutating click.
        if action in BUILD_ACTIONS:
            if self.station['interaction'] == 'rail-planner':
                for field in ('rail_arrow_point', 'rail_goal_point'):
                    self.world_point(field)
                if not self.fixture['rail_anchor_points']:
                    raise RouteError('The selected rail has no authored planner anchor')
            elif self.case['target'] in DIRECTIONAL:
                steps = self.fixture.get('rotate_steps')
                if type(steps) is not int or not 0 <= steps <= 16:
                    raise RouteError('Calibrate the held item rotation on the Mini first')
            if self.case['target'] in DIRECTIONAL and not self.fixture.get('orientation_reference'):
                raise RouteError('The placed orientation needs a genuine calibrated screenshot witness')
            if action == 'place':
                self.world_point('stock_point')
        if action == 'finish-remove':
            self.world_point('recovery_point')
            if not self.fixture.get('chest_item_point') or not self.fixture.get('chest_tooltip_region'):
                raise RouteError('Calibrate the storage chest’s first occupied item slot on the Mini')
            if self.scoped_ocr and not self.fixture.get('chest_panel_region'):
                raise RouteError('Calibrate the recovery chest heading before scoped recognition')
        if action in PLANNER_ACTIONS:
            selection = self.region('selection_region', self.selection_hit, 3)
            if selection.contains(*self.neighbor):
                raise RouteError('Planner selection intersects the protected neighbor')
            if self.station.get('planner_tool') and (
                    not self.fixture.get('planner_tool_point') or not self.fixture.get('planner_tooltip_region')):
                raise RouteError('Calibrate the ghost-filtered planner’s quickbar spot and visible tooltip')
            if self.station['interaction'] == 'rail-planner':
                if 'target_hit_point' not in self.fixture or 'selection_region' not in self.fixture:
                    raise RouteError('Calibrate a single-rail planner selection around its actual hit point')
                if any(selection.contains(*point) for point, _ in self.rail_neighbors):
                    raise RouteError('Rail planner selection intersects an authored adjoining rail')
        if action in BUILD_ACTIONS and self.case['target'] in DIRECTIONAL:
            reference = self.fixture['orientation_reference']
            if reference['direction'] != self.station['direction'] or reference['state'] != (
                    'ghost' if action == 'ghost' else 'body'):
                raise RouteError('Orientation witnesses must show the intended direction and body/ghost state')
            self.orientation_frames = tuple(self.vision.frame(Path(reference[key])) for key in ('present', 'empty'))

    def entity_hit(self, field, default):
        return self.world_point(field) if field in self.fixture else default

    def orient(self, frame):
        if self.case['target'] not in DIRECTIONAL:
            return
        reference = self.fixture['orientation_reference']
        if reference['direction'] != self.station['direction']:
            raise RouteError('The observed orientation reference is from a different facing')
        present, empty = self.orientation_frames
        score, ground = orientation_score(frame, self.target_region, present, empty, Box(*reference['region']))
        if score > reference.get('max_error', 37) or ground - score < reference.get('minimum_advantage', 10):
            raise RouteError(f'On-screen orientation did not match the calibrated sprite ({score:.1f} vs {ground:.1f})')
        self.witness(f'The sprite at the exact site matches the authored facing {self.station["direction"]}.')

    def build(self, ghost):
        if not ghost:
            stock = self.world_point('stock_point')
            name = self.friendly(self.station['stock']['name'])
            self.observe(stock, name)
            self.mod_pointer('click', stock, self.fixture.get('inventory_modifier', 'ctrl'))
            self.sleep(.2)
        self.key(self.fixture['quickbar_key'])
        if self.station['interaction'] == 'rail-planner':
            arrow, goal = self.world_point('rail_arrow_point'), self.world_point('rail_goal_point')
            if min((ax - arrow[0])**2 + (ay - arrow[1])**2 for ax, ay in self.fixture['rail_anchor_points']) > (
                    4 * self.fixture['pixels_per_tile'])**2:
                raise RouteError('Rail planner arrow does not match a saved authored endpoint')
            self.pointer('move', arrow)
            self.sleep(.2)
            candidate = self.frame()
            if green_arrow(candidate, self.region('rail_arrow_region', arrow, 10)) < 4:
                raise RouteError('The native green rail-planner arrow is not visible')
            if ghost:
                self.mod_pointer('click', arrow, 'shift')
            else:
                self.pointer('click', arrow)
            self.pointer('move', goal)
            self.sleep(.22)
            if self.rail_goal_region:
                preview = self.frame('rail-goal-preview')
                if not clear_rail_preview(preview, self.before, self.rail_goal_region):
                    raise RouteError('The scoped rail route preview did not show a clear green build path')
            if ghost:
                self.mod_pointer('click', goal, 'shift')
            else:
                self.pointer('click', goal)
        else:
            self.pointer('move', self.target)
            for _ in range(self.fixture.get('rotate_steps', 0)):
                self.key('r')
            if ghost:
                self.mod_pointer('click', self.target, 'shift')
            else:
                self.pointer('click', self.target)
        self.action = self.frame('action')
        self.clear_held_tool()
        stable = self.parked()
        if self.vision.difference(self.before, stable, self.target_region) < self.fixture.get('map_change_minimum', 4):
            raise RouteError('The exact footprint did not acquire a visible object')
        self.orient(stable)
        if self.fixture.get('verify_build_neighbor'):
            self.verify_neighbor(stable)
        else:
            self.verify_adjacent_rails(stable)
        self.after = self.observe(self.target_hit, self.named,
                                  state='ghost' if ghost else 'body', label='after')
        self.witness(f'The native inspector identifies {self.named} as a {"ghost" if ghost else "body"} at the calibrated site.')

    def planner(self, action):
        tool = self.station.get('planner_tool')
        if tool:
            point = self.fixture['planner_tool_point']
            self.pointer('move', point)
            self.sleep(.35)
            proof = self.frame('ghost-only-planner')
            region = Box(*self.fixture['planner_tooltip_region'])
            title = tool['label']
            if not self.native_caption(proof, title, region):
                raise RouteError('The configured ghost-only planner was not visible')
            self.pointer('click', point)
        elif self.fixture.get('planner_button_point'):
            self.pointer('click', self.fixture['planner_button_point'])
        else:
            self.key(self.fixture.get('planner_key', 'alt+d'))
        r = self.region('selection_region', self.selection_hit, 3)
        endpoints = (r.left, r.top, r.right - 1, r.bottom - 1)
        if action == 'cancel-remove':
            self.mod_pointer('drag', endpoints, 'shift')
        else:
            self.desktop.push(('drag', *endpoints))
        self.action = self.frame('action')
        self.clear_held_tool()
        if action == 'finish-remove':
            self.finish_removal()
            return
        stable = self.parked()
        if action == 'cancel-ghost':
            if self.vision.difference(self.before, stable, self.target_region) < self.fixture.get('map_change_minimum', 4):
                raise RouteError('The planned ghost still looks unchanged')
            state = 'absent'
        else:
            green_fraction = self.fixture.get('mark_maximum_green_fraction', 1)
            before, after = (red_marker(frame, self.mark_region, green_fraction) for frame in (self.before, stable))
            threshold = self.fixture.get('mark_minimum_coverage', .07)
            size = self.mark_region.width * self.mark_region.height
            was_marked, is_marked = before / size >= threshold, after / size >= threshold
            if (was_marked, is_marked) != (action == 'cancel-remove', action == 'remove'):
                raise RouteError(f'The target’s red demolition mark did not change as expected ({before} to {after})')
            state = 'body'
        self.after = self.observe(self.target_hit, self.named, state=state, label='after')
        self.verify_neighbor(stable)
        if action == 'cancel-ghost':
            self.witness('The ghost disappeared from the selected footprint; the neighboring body stayed visible and unmarked.')
        else:
            transition = 'appeared' if action == 'remove' else 'cleared'
            self.witness(f'The target body remained visible, its red mark {transition}, and the neighbor stayed unmarked.')

    def verify_neighbor(self, stable):
        self.verify_unmarked(stable, self.neighbor_region, 'neighboring entity')
        for region in self.protected_regions:
            self.verify_unmarked(stable, region, 'protected footprint')
        self.observe(self.entity_hit('neighbor_hit_point', self.neighbor), self.neighbor_name)
        self.verify_adjacent_rails(stable)
        if self.fixture.get('support_rail_point'):
            point = self.world_point('support_rail_point')
            region = self.region('support_rail_region', point, round(self.fixture['pixels_per_tile'] * .35))
            self.verify_unmarked(stable, region, 'station support rail')
            self.observe(point, 'straight rail', label='station-support-after')

    def verify_unmarked(self, stable, region, description):
        threshold = self.fixture.get('neighbor_mark_minimum_coverage', .07)
        area = region.width * region.height
        green_fraction = self.fixture.get('mark_maximum_green_fraction', 1)
        if any(red_marker(frame, region, green_fraction) / area >= threshold for frame in (self.before, stable)):
            raise RouteError(f'The {description} has a visible red demolition mark')

    def adjoining_rail_view(self, point):
        by_anchor = self.fixture.get('rail_neighbor_views', {})
        override = by_anchor.get(f'{point[0]},{point[1]}')
        radius = round(self.fixture['pixels_per_tile'] * .35)
        if not override:
            return point, self.region('rail_neighbor_region', point, radius)
        hit = tuple(override['hit_point'])
        region = Box(*override['region'])
        scale = self.fixture['pixels_per_tile']
        if ((hit[0] - point[0]) ** 2 + (hit[1] - point[1]) ** 2 > scale ** 2
                or region.clip(self.world) != region or not region.contains(*hit)):
            raise RouteError('The scoped rail view must overlap its saved anchor footprint')
        return hit, region

    def verify_adjacent_rails(self, stable):
        for point, name in self.rail_neighbors:
            hit, region = self.adjoining_rail_view(point)
            self.verify_unmarked(stable, region, name)
            action = self.case['action']
            # Native removal updates the end treatment on the remaining rail.
            tolerance = 12 if action == 'finish-remove' else 4
            inspect_rails = self.fixture.get('verify_adjoining_rail_inspectors')
            if inspect_rails:
                tolerance = self.fixture.get('adjoining_rail_tolerance', tolerance)
            if action in PLANNER_ACTIONS and self.vision.difference(self.before, stable, region) > tolerance:
                minimum = self.fixture.get('adjoining_rail_min_similarity')
                if not inspect_rails or minimum is None or not self.adjoining_rail_shape_matches(stable, region, minimum):
                    raise RouteError('The protected adjoining rail changed visibly')
            if inspect_rails:
                self.observe(hit, name, label='protected-adjoining-after')

    def adjoining_rail_shape_matches(self, stable, region, minimum):
        # A brightness change can preserve all rail edges at their exact positions.
        original, current = [scene_edges(self.vision, frame, region) for frame in (self.before, stable)]
        original_energy = sum(edge * edge for edge in original)
        current_energy = sum(edge * edge for edge in current)
        if min(original_energy, current_energy) < 35000:
            return False
        similarity = sum(a * b for a, b in zip(original, current)) / sqrt(original_energy * current_energy)
        return similarity >= minimum

    def finish_removal(self):
        target = self.target_hit
        for _ in range(self.fixture.get('demolition_polls', 16)):
            stable = self.parked()
            if self.vision.difference(self.before, stable, self.target_region) >= self.fixture.get('map_change_minimum', 4):
                try:
                    self.observe(target, self.named, state='absent')
                except RouteError:
                    pass
                else:
                    self.after = self.observe(target, self.named, state='absent', label='after')
                    self.verify_neighbor(stable)
                    self.settled = self.verify_recovery(expected=True)
                    self.witness('The selected body disappeared, its item arrived in robot storage, and the neighbor stayed unmarked.')
                    return
            self.sleep(.5)
        raise RouteError('Native demolition did not finish within the screenshot polling budget')

    def verify_recovery(self, expected):
        recovery = self.world_point('recovery_point')
        self.observe(recovery, self.friendly(self.station['robot_storage']['name']))
        self.pointer('click', recovery)
        self.sleep(.25)
        # This calibrated slot is in the opened chest UI, outside the map playfield.
        point = self.fixture['chest_item_point']
        self.pointer('move', point)
        self.sleep(.55)
        proof = self.frame('check-recovered-item' if expected else 'check-empty-recovery')
        boundary = self.fixture.get('chest_panel_region')
        panel = Box(*boundary) if boundary else proof.bounds
        title = self.friendly(self.station['robot_storage']['name'])
        if not self.native_caption(proof, title, panel):
            raise RouteError('The open recovery storage chest was not identified')
        region = Box(*self.fixture['chest_tooltip_region'])
        name = self.friendly(self.fixture['item'])
        quality = self.station.get('recovery_result', {}).get('quality')
        if expected and quality and quality != 'normal':
            name = f'{name} ({quality})'
        if self.scoped_ocr:
            verified = (recovery_caption(proof.path, point, name) if expected
                        else recovery_slot_empty(proof.path, point))
        else:
            verified = bool(self.native_caption(proof, name, region)) == expected
        if not verified:
            raise RouteError('The checked storage inventory does not show the expected recovered-item state')
        self.key('escape')
        return proof

    def run(self):
        action = self.case['action']
        self.check_readiness(action)
        if action == 'finish-remove':
            self.verify_recovery(expected=False)
        target = self.target_hit
        initial = self.station['state']
        state = 'absent' if initial == 'empty' else 'ghost' if initial == 'ghost' else 'body'
        self.observe(target, self.named, state=state)
        if action in PLANNER_ACTIONS or self.fixture.get('verify_build_neighbor'):
            self.observe(self.entity_hit('neighbor_hit_point', self.neighbor), self.neighbor_name)
        if self.fixture.get('support_rail_point'):
            self.observe(self.world_point('support_rail_point'), 'straight rail', label='station-support-before')
        if action in PLANNER_ACTIONS:
            if self.fixture.get('verify_adjoining_rail_inspectors'):
                for point, name in self.rail_neighbors:
                    hit, _ = self.adjoining_rail_view(point)
                    self.observe(hit, name, label='protected-adjoining-before')
        self.before = self.parked('before')
        if action in BUILD_ACTIONS:
            self.build(ghost=action == 'ghost')
        else:
            self.planner(action)
        self.evidence()
        roles = ('before', 'action', 'after')
        if action == 'finish-remove':
            roles += ('settled',)
        return {'checks': self.checks, 'fixture_save_sha256': self.fixture['fixture_save_sha256'],
                'captures': {role: str(getattr(self, role).path) for role in roles}}


def run_native_case(desktop, case, fixture, vision=None):
    return NativeRoute(desktop, case, fixture, vision).run()
