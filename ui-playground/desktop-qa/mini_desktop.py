"""Drive Factorio through the Mac Mini's Aqua desktop using Quartz and screenshots."""
import re
from pathlib import Path
import shlex
import subprocess
import tempfile
import time

from library_routes import Box, RouteError, Vision, calibrate_library_desktop, normalized
from bay_routes import BayRoute, ScopedBayRoute
from bay_scoped_text import BayRemovalRoute, fallback_enabled
from placement_routes import PlacementRoute
from prepare_bays import digest
from scoped_text import control as scoped_control, point as scoped_point


KEY_CODES = dict(zip('asdfhgzxcvbnmqwertyuiopljk123465=9780-[]\\;\',./', (
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 45, 46, 12, 13, 14, 15, 17, 16, 32, 34, 31, 35,
    37, 38, 40, 18, 19, 20, 21, 23, 22, 24, 25, 26, 28, 29, 27, 33, 30, 42, 41, 39, 43, 47, 44,
)))
KEY_CODES.update(escape=53, tab=48, enter=36, return_=36, space=49, backspace=51,
                 left=123, right=124, down=125, up=126)
SCREEN_CAPTURE_RETRY_EXIT = 75


def shell_command(parts):
    return ' '.join(shlex.quote(str(part)) for part in parts)


class MiniDesktop:
    def __init__(self, adapter, evidence):
        self.adapter, self.evidence = adapter, evidence
        self.serial = 0
        self.recording = None
        run_name, case_id, attempt = evidence.parts[-3:]
        self.capture_archive = f'{adapter.profile}/campaign-captures/{run_name}/{case_id}/{attempt}'
        self.capture_copies = []

    def push(self, *actions):
        commands = []
        for action in actions:
            kind, *values = action
            if kind == 'pause':
                commands.append(shell_command(['/bin/sleep', str(float(values[0]))]))
                continue
            if kind == 'key':
                *modifiers, symbol = str(values[0]).lower().split('+')
                if symbol not in KEY_CODES or any(part not in {'shift', 'cmd', 'alt', 'ctrl'} for part in modifiers):
                    raise RouteError(f'Unknown Quartz keyboard chord {values[0]!r}')
                values = [KEY_CODES[symbol], '+'.join(modifiers)] if modifiers else [KEY_CODES[symbol]]
            if kind == 'hold':
                if len(values) != 2 or values[0] not in KEY_CODES:
                    raise RouteError(f'Unknown Quartz held key {values!r}')
                values[0] = KEY_CODES[values[0]]
            if kind not in {'click', 'right', 'move', 'scroll', 'key', 'hold', 'drag', 'type'}:
                raise RouteError(f'Unknown Quartz action {kind!r}')
            commands.append(shell_command([str(self.adapter.driver), kind, *map(str, values)]))
        if commands:
            started = time.monotonic()
            self.adapter.remote(' && '.join(commands))
            if self.recording is not None:
                self.recording.input(actions, started, time.monotonic())

    def type_text(self, value):
        self.push(('type', value))

    def drag(self, start, end):
        self.push(('drag', *start, *end))

    def capture(self, label):
        safe = re.sub(r'[^a-zA-Z0-9_-]', '-', label)
        self.serial += 1
        local = self.evidence / f'{self.serial:04}-{safe}.png'
        remote = f'{self.capture_archive}/{local.name}'
        acquire = shell_command(['/usr/sbin/screencapture', '-x', remote])
        # Distinguish screencapture's exit 1 from mkdir, cat, or SSH failures.
        command = (f'{{ {acquire} || {{ capture_status=$?; '
                   f'[ "$capture_status" -ne 1 ] || exit {SCREEN_CAPTURE_RETRY_EXIT}; '
                   'exit "$capture_status"; }; }')
        if self.serial == 1:
            command = shell_command(['/bin/mkdir', '-p', self.capture_archive]) + ' && ' + command
        command += ' && ' + shell_command(['/bin/cat', remote])
        for attempt in range(2):
            started = time.monotonic()
            try:
                data = self.adapter.remote(command, binary=True)
            except RouteError as error:
                cause = error.__cause__
                if (attempt or not isinstance(cause, subprocess.CalledProcessError)
                    or cause.returncode != SCREEN_CAPTURE_RETRY_EXIT):
                    raise
                time.sleep(.18)
            else:
                break
        finished = time.monotonic()
        if not data.startswith(b'\x89PNG\r\n\x1a\n'):
            raise RouteError('The Mini did not return a native PNG capture')
        local.write_bytes(data)
        self.capture_copies.append(local)
        if self.recording is not None:
            self.recording.capture(local, started, finished)
        return local

    def compact_capture_copies(self, retained):
        # Every capture is already stored in the case's persistent Mini directory.
        for path in self.capture_copies:
            if path not in retained:
                try:
                    path.unlink()
                except OSError:
                    # The local duplicate can stay if it is in use.
                    pass


class Adapter:
    machine = 'Mac-Mini-Refurbished'
    capture_method = 'macOS Quartz pointer and keyboard input, macOS screencapture'

    def __init__(self, archive, calibration):
        self.calibration = calibration
        self.host = 'mini-refurbished-tailscale'
        self.connection = tempfile.TemporaryDirectory(prefix='fabric-mini-ssh-', dir='/tmp')
        self.ssh_options = [
            '-o', 'BatchMode=yes', '-o', 'ControlMaster=auto', '-o', 'ControlPersist=30',
            '-o', f'ControlPath={self.connection.name}/control',
        ]
        self.profile = calibration['remote_profile']
        if not re.fullmatch(r'/Users/ditached/fabric-lab/[a-zA-Z0-9_-]+', self.profile):
            raise RouteError('Choose a disposable profile inside the Mini Factorio lab')
        self.driver = Path(self.profile) / 'mini-input'
        self.archive_sha256 = digest(archive)
        target = f'{self.profile}/mods/{archive.name}'
        status = self.remote(shell_command(['/usr/bin/shasum', '-a', '256', target]))
        if status.split()[0] != self.archive_sha256:
            raise RouteError('The Mini archive hash differs from the selected candidate')
        self.remote(f'/usr/bin/grep -F {shlex.quote("Loading mod fabric-ui-playground " + archive.stem.rsplit("_", 1)[1])} '
                    f'{shlex.quote(self.profile + "/factorio-current.log")} >/dev/null')
        script = Path(__file__).with_name('mini_input.swift')
        self.transfer(str(script), f'{self.host}:{self.profile}/{script.name}')
        self.remote(shell_command(['/usr/bin/xcrun', 'swiftc', f'{self.profile}/{script.name}', '-o', str(self.driver)]))
        if self.remote(shell_command([str(self.driver), 'trusted'])).strip() != 'true':
            raise RouteError('The Mac Mini Quartz driver lacks Accessibility permission')
        self.vision = Vision(calibration.get('recognizer'))
        self.loaded_fixtures = set()

    def remote(self, command, binary=False):
        try:
            return subprocess.check_output(['ssh', *self.ssh_options, self.host, command],
                                           timeout=30, text=not binary)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            raise RouteError(f'Mac Mini command failed: {error}') from error

    def transfer(self, source, target):
        try:
            subprocess.run(['scp', '-q', *self.ssh_options, source, target], check=True, timeout=30)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            raise RouteError(f'Mac Mini file transfer failed: {error}') from error

    def match(self, desktop, label, stage, attempts=5, central=False, fallback_region=None, scoped=None):
        for _ in range(attempts):
            frame = self.vision.frame(desktop.capture(stage))
            width, height = frame.bounds.width, frame.bounds.height
            central_column = Box(round(width * .35), round(height * .33),
                                 round(width * .65), round(height * .70))
            if scoped:
                native = scoped_control(frame.path, scoped)
                if native is None and scoped == 'menu-load':
                    native = scoped_control(frame.path, 'menu-load-editor')
                point = scoped_point(native) if native else None
                if point is not None:
                    return point
                time.sleep(.24)
                continue
            point = self.control_in(frame, label, central_column if central else None)
            if point is None and fallback_region:
                point = self.control_in(frame, label, Box(*fallback_region), block=True)
            if point is not None:
                return point
            time.sleep(.24)
        raise RouteError(f'Cannot find the visible {label!r} control')

    def control_in(self, frame, label, region=None, *, block=False):
        points = [item.box.center for item in self.vision.labels(frame, region or frame.bounds, block=block)
                  if normalized(item.text) == normalized(label)]
        return points[0] if len(points) == 1 else None

    def load(self, desktop, fixture, expected, scoped=False):
        label = 'qa-fabric'
        cache = f'{self.profile}/fixtures/qa-{expected}.zip'
        if expected not in self.loaded_fixtures:
            self.remote(shell_command(['/bin/mkdir', '-p', f'{self.profile}/fixtures']))
            self.transfer(str(fixture), f'{self.host}:{cache}')
            if self.remote(shell_command(['/usr/bin/shasum', '-a', '256', cache])).split()[0] != expected:
                raise RouteError('Transferred fixture did not match the canonical save hash')
            self.loaded_fixtures.add(expected)
        remote_saves = f'{self.profile}/saves'
        # Only clean up the adapter's save names. Keep the original report and any manual saves.
        selected = f'{remote_saves}/{label}.zip'
        engine_log = f'{self.profile}/factorio-current.log'
        prepared = self.remote(
            f'/usr/bin/find {shlex.quote(remote_saves)} -maxdepth 1 -name "qa-*.zip" -type f -delete && '
            + shell_command(['/bin/cp', cache, selected]) + ' && '
            + shell_command(['/usr/bin/shasum', '-a', '256', selected]) + ' && '
            + shell_command(['/usr/bin/stat', '-f', '%z', engine_log])
        )
        checked, offset = prepared.strip().splitlines()
        if checked.split()[0] != expected:
            raise RouteError('The actual save in the Mini chooser differs from the pinned checkpoint')
        log_offset = int(offset)
        for _ in range(4):
            try:
                menu = self.match(desktop, 'Load game', 'find-game-menu', 1, central=True,
                                  scoped='menu-load' if scoped else None)
                break
            except RouteError:
                desktop.push(('key', 'escape'), ('pause', .22))
        else:
            raise RouteError('Could not reach the native Factorio game menu')
        desktop.push(('click', *menu), ('pause', .24))
        for _ in range(5):
            frame = self.vision.frame(desktop.capture('find-pinned-save'))
            if scoped:
                save = scoped_control(frame.path, 'save-alias')
                load = scoped_control(frame.path, 'activate-load')
                if save and load:
                    save, load = scoped_point(save), scoped_point(load)
                    break
                time.sleep(.24)
                continue
            save_column = Box(0, 0, round(frame.bounds.width * .40), frame.bounds.bottom)
            save = self.control_in(frame, label, save_column)
            if save is None:
                crop = self.calibration.get('first_save_region', (
                    round(frame.bounds.width * .2302), round(frame.bounds.height * .3046),
                    round(frame.bounds.width * .2729), round(frame.bounds.height * .3250),
                ))
                save = self.control_in(frame, label, Box(*crop), block=True)
            load = self.control_in(frame, 'Load')
            if load is None:
                crop = self.calibration.get('load_button_region', (
                    round(frame.bounds.width * .7427), round(frame.bounds.height * .6852),
                    round(frame.bounds.width * .7688), round(frame.bounds.height * .7120),
                ))
                load = self.control_in(frame, 'Load', Box(*crop), block=True)
            if save is not None and load is not None:
                break
            time.sleep(.24)
        else:
            raise RouteError('The pinned save and Load button are not both visible in Factorio')
        desktop.push(('click', *save), ('pause', .16), ('click', *load), ('pause', 1.5))
        self.match(desktop, 'View Template Library', 'fixture-loaded',
                   fallback_region=self.calibration.get('loaded_sidebar_region'),
                   scoped='library-status' if scoped else None)
        loaded = self.remote(shell_command(['/usr/bin/tail', '-c', f'+{log_offset + 1}', engine_log]))
        if not any(f'Loading map {selected}:' in line for line in loaded.splitlines()):
            raise RouteError('Factorio did not report reloading the exact pinned save')

    def start_case(self, case, path, detail, manifest, case_root):
        desktop = MiniDesktop(self, case_root)
        view = dict(self.calibration.get('view', {}))
        view.update(self.calibration.get(case['family'], {}))
        view.update(self.calibration.get('cases', {}).get(case['case_id'], {}))
        scoped = (case['family'] == 'instance-placement' and case['action'] == 'remove-confirm'
                  and case['setup'].get('build_mode') == 'instant'
                  and view.get('instant_remove_scoped_ocr'))
        self.load(desktop, path, detail['sha256'],
                  scoped=bool(scoped or fallback_enabled(view) or self.calibration.get('scoped_native_loader')))
        if case['family'] == 'template-library':
            view = calibrate_library_desktop(desktop, case, manifest, {**self.calibration, **view}, self.vision)
        if case['family'] == 'bay-slots' and 'slot_map_regions' in view:
            view['slot_map_region'] = view['slot_map_regions'][str(case['setup']['slot'])]
            picker_is_opened = case['action'] == 'hover' or (case['action'] == 'apply' and case['setup']['choice'] != 0)
            if picker_is_opened and 'slot_focused_map_region' in view:
                view['slot_map_region'] = view['slot_focused_map_region']
        return desktop, view

    def run_removal_case(self, desktop, case, view, vision):
        scoped = fallback_enabled(view)
        route_class = BayRemovalRoute if scoped else PlacementRoute
        route = route_class(desktop, case, view, vision)
        route.editor()
        before = route.frame('before')
        editor = route.panel(before, 'Edit Instance')
        bay = route.require(before, 'Bay spine', editor, partial=True)
        route.pointer('click', (editor.right - round(20 * route.scale), bay.box.center[1]))
        pending, panel = route.wait_title('Remove Template?')
        action = route.frame('action')
        if scoped and not route.confirm_bay_prompt(action):
            raise RouteError('The visible removal dialog does not identify Bay spine')
        operation = case['action']
        if operation == 'confirm':
            remove_label = route.label(action, 'Remove', route.panel(action, 'Remove Template?'))
            remove = remove_label.box.center if remove_label else view.get('removal_confirm_point') if not scoped else None
            if not remove:
                raise RouteError('Calibrate the visible Remove button in the verified confirmation')
            next_button = view.get('removal_add_point')
            if not next_button:
                raise RouteError('Calibrate the released Add a Template button after Bay removal')
            desktop.push(('click', *remove), ('pause', .75), ('click', *next_button), ('pause', .25))
            after = route.frame('after')
            add_region = Box(*view['removal_add_panel'])
            route.require(after, 'Position', add_region)
            route.require(after, 'Add a Template', add_region)
            target = Box(*view['removal_native_map'])
            def red(frame):
                colors = vision.pixels(frame, target)
                return sum(r > 125 and r > 1.7*g and r > 1.7*b
                           for r, g, b in zip(colors[0::3], colors[1::3], colors[2::3]))
            if red(after) < red(before) + 20:
                raise RouteError('The Add panel did not open in a frame with visible native demolition marks')
        else:
            if operation == 'close':
                title = route.require(action, 'Remove Template?')
                visible_close = view.get('removal_modal_close')
                if not visible_close:
                    raise RouteError('Calibrate the visible close button in the removal dialog')
                if abs(title.box.center[1] - visible_close[1]) > 12:
                    raise RouteError('Removal dialog moved away from its calibrated close icon')
                route.pointer('click', visible_close)
            else:
                cancel_label = route.label(action, 'Cancel', route.panel(action, 'Remove Template?'))
                cancel = cancel_label.box.center if cancel_label else view.get('removal_cancel_point') if not scoped else None
                if not cancel:
                    raise RouteError('Calibrate the visible Cancel button in the verified confirmation')
                route.pointer('click', cancel)
            time.sleep(.24)
            after = route.frame('after')
        route.expect_closed(after, 'Remove Template?')
        editor = route.panel(after, 'Edit Instance')
        route.require(after, 'The Grid', editor, partial=True)
        # The placement dialog may overlay the old Bay row. The confirmed
        # animation must still expose its disappearance in the unobscured left column.
        bay_after = route.label(after, 'Bay spine', editor, partial=True)
        if (bay_after is None) != (operation == 'confirm'):
            raise RouteError('Bay spine changed unexpectedly after the removal dialog')
        checks = ['The exact removal dialog closed and The Grid remained in the instance.',
                  'Bay spine left the instance.' if operation == 'confirm' else 'Bay spine remained in the instance.']
        if operation == 'confirm':
            checks.append('The Add a Template panel opened while native red deconstruction marks remained.')
        else:
            bay_class = ScopedBayRoute if scoped else BayRoute
            bay = bay_class(desktop, case, view, vision)
            assignments = case['setup']['assignments']
            bay.values(before, assignments)
            bay.values(after, assignments)
            checks.append('All three slot assignments remained unchanged.')
        return {'checks': checks, 'captures': dict(before=before.path, action=action.path, after=after.path)}


def connect(archive, calibration):
    return Adapter(archive, calibration)
