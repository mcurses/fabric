#!/usr/bin/env python3
"""Build a native route view from measured pixels in a genuine game capture."""
import argparse
import json
from math import hypot
from pathlib import Path
import sys

from library_routes import Box, RouteError, Vision
from native_routes import bind_native_view, manifest_station


def measure(camera, landmarks):
    if len(landmarks) < 2:
        raise RouteError('Measure at least two known entity centers in the same screenshot')
    tile_x, tile_y, pixel_x, pixel_y = zip(*landmarks)
    count = len(landmarks)
    mean_x, mean_y = sum(tile_x) / count, sum(tile_y) / count
    mean_px, mean_py = sum(pixel_x) / count, sum(pixel_y) / count
    numerator, denominator = 0, 0
    for x, y, px, py in landmarks:
        dx, dy = x - mean_x, y - mean_y
        numerator += dx * (px - mean_px) + dy * (py - mean_py)
        denominator += dx * dx + dy * dy
    if denominator < 4:
        raise RouteError('Use landmarks at least a few world tiles apart')
    scale = numerator / denominator
    camera_pixel = [mean_px + (camera['x'] - mean_x) * scale, mean_py + (camera['y'] - mean_y) * scale]
    for x, y, px, py in landmarks:
        ex, ey = mean_px + (x - mean_x) * scale, mean_py + (y - mean_y) * scale
        if hypot(px - ex, py - ey) > 3:
            raise RouteError('Landmark pixels disagree by more than three pixels; use ground centers at one zoom')
    return scale, camera_pixel


def straight_rail_geometry(case, manifest, view):
    calibrated = bind_native_view(case, manifest, view)
    tx, ty = calibrated['target_point']
    scale = view['pixels_per_tile']

    def offset(point, x, y):
        return [round(point[0] + x * scale), round(point[1] + y * scale)]

    origin = (tx, ty)
    result = {
        'target_hit_point': offset(origin, -.04, .02),
        'target_region': [*offset(origin, -1.13, -.75), *offset(origin, .65, .76)],
        'ghost_region': [*offset(origin, -.86, -.45), *offset(origin, .23, .68)],
        'selection_region': [*offset(origin, -.63, -.34), *offset(origin, .26, .36)],
        'mark_minimum_coverage': .07,
    }
    if case['action'] in ('place', 'ghost'):
        station = calibrated['station']
        if station['direction'] != 4 or len(calibrated['rail_anchor_points']) != 1:
            raise RouteError('The first rail cases require the measured horizontal straight-rail approach')
        arrow = offset(calibrated['rail_anchor_points'][0], -.42, -.23)
        goal = offset(origin, -.04, .02)
        result.update(rail_arrow_point=arrow, rail_goal_point=goal,
                      rail_arrow_region=[*offset(arrow, -.4, -.35), *offset(arrow, .42, .39)])
    return result


def run(args):
    plan = json.loads(args.plan.read_text())
    manifest = json.loads(args.fixtures.read_text())
    case = next(row for row in plan['cases'] if row['case_id'] == args.case)
    fixture = next(row for row in manifest['fixtures'] if row.get('case_id') == args.case)
    camera = fixture['observed']['camera']['position']
    frame = Vision().frame(args.capture)
    world = Box(*args.playfield)
    if world.clip(frame.bounds) != world or min(world.width, world.height) < 1:
        raise RouteError('The measured playfield must fit inside the captured screenshot')
    scale, camera_pixel = measure(camera, args.landmark)
    details = json.loads(args.details.read_text()) if args.details else {}
    selected = [case]
    if args.first_straight_rail_batch:
        ids = {f'GUI-{number:04d}' for number in range(499, 505)}
        if case['case_id'] not in ids:
            raise RouteError('The measured calibration checkpoint must be one of GUI-0499 through GUI-0504')
        selected = [row for row in plan['cases'] if row['case_id'] in ids]
    views = {}
    for row in selected:
        frozen, _, _ = manifest_station(row, manifest)
        view = {'playfield': args.playfield, 'display_scale': args.display_scale,
                'camera_position': frozen['observed']['camera']['position'], 'pixels_per_tile': scale,
                'camera_pixel': camera_pixel}
        if args.first_straight_rail_batch:
            view['calibration'] = {**straight_rail_geometry(row, manifest, view), **details.get('common', {}),
                                   **details.get('cases', {}).get(row['case_id'], {})}
        else:
            view['calibration'] = details
        calibrated = bind_native_view(row, manifest, view)
        views[row['case_id']] = view
        print(row['case_id'], 'target:', calibrated['target_point'], 'neighbor:', calibrated['neighbor_point'],
              'rail anchors:', calibrated['rail_anchor_points'], file=sys.stderr)
    print(json.dumps(views, indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('plan', 'fixtures', 'capture'):
        parser.add_argument('--' + name, type=Path, required=True)
    parser.add_argument('--case', required=True)
    parser.add_argument('--playfield', nargs=4, type=int, required=True, metavar=('LEFT', 'TOP', 'RIGHT', 'BOTTOM'))
    parser.add_argument('--display-scale', type=float, required=True)
    parser.add_argument('--landmark', type=float, nargs=4, action='append', required=True,
                        metavar=('WORLD_X', 'WORLD_Y', 'SCREEN_X', 'SCREEN_Y'))
    parser.add_argument('--details', type=Path)
    parser.add_argument('--first-straight-rail-batch', action='store_true')
    run(parser.parse_args())
