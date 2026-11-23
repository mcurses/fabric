"""Capture the Mini's Factorio playfield and timestamp the real input."""
import os
import select
import shlex
import subprocess
import time

from library_routes import RouteError


class Recording:
    def __init__(self, desktop):
        self.desktop = desktop
        self.adapter = desktop.adapter
        self.remote_path = f'{self.adapter.profile}/case-{desktop.evidence.name}.mp4'
        self.path = desktop.evidence / 'interaction.mp4'
        self.intervals = []
        self.actions = []
        self.captures = {}
        self.origin = None
        self.process = None

    def __enter__(self):
        region = self.adapter.calibration.get('recording_region', [0, 56, 1920, 926])
        x, y, width, height = map(int, region)
        command = [
            '/opt/homebrew/bin/ffmpeg', '-hide_banner', '-loglevel', 'error', '-y',
            '-f', 'avfoundation', '-pixel_format', 'nv12', '-capture_cursor', '1',
            '-capture_mouse_clicks', '1', '-framerate', '15', '-i', '0:none',
            '-vf', f'crop={width}:{height}:{x}:{y}', '-an', '-c:v', 'h264_videotoolbox',
            '-b:v', '2400k', '-stats_period', '1', '-progress', 'pipe:1',
            '-t', '180', self.remote_path,
        ]
        with (self.desktop.evidence / 'recording.log').open('wb') as log:
            self.process = subprocess.Popen(
                ['ssh', '-T', *self.adapter.ssh_options, self.adapter.host,
                 ' '.join(shlex.quote(value) for value in command)],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log, bufsize=0,
            )
        until = time.monotonic() + 10
        received = b''
        while time.monotonic() < until:
            if not select.select([self.process.stdout], [], [], .5)[0]:
                continue
            packet = os.read(self.process.stdout.fileno(), 4096)
            if not packet:
                break
            received += packet
            while b'\n' in received:
                line, received = received.split(b'\n', 1)
                if line.startswith(b'out_time_us='):
                    value = line.partition(b'=')[2].strip()
                    if value.isdigit() and int(value) > 0:
                        self.origin = time.monotonic() - int(value) / 1_000_000
                        return self
        self.stop()
        raise RouteError('The Mini recording never received its first encoded frame')

    def input(self, actions, start, end):
        if not any(action[0] != 'pause' for action in actions):
            return
        begin = max(0, start - self.origin - .18)
        finish = end - self.origin + .27
        self.actions.extend(list(action) for action in actions if action[0] != 'pause')
        if self.intervals and begin <= self.intervals[-1][1]:
            self.intervals[-1][1] = max(self.intervals[-1][1], finish)
        else:
            self.intervals.append([begin, finish])

    def capture(self, path, start, end):
        self.captures[path.resolve()] = (start - self.origin, end - self.origin)

    def stop(self):
        if self.process.poll() is None:
            try:
                self.process.communicate(input=b'q\n', timeout=8)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.communicate()
        else:
            self.process.communicate()

    def __exit__(self, error_type, _error, _trace):
        time.sleep(.35)
        self.stop()
        if self.process.returncode != 0:
            if error_type is None:
                raise RouteError('The Mini recording did not close successfully')
            return
        try:
            self.adapter.transfer(f'{self.adapter.host}:{self.remote_path}', str(self.path))
            self.adapter.remote('/bin/rm -f ' + shlex.quote(self.remote_path))
        except RouteError:
            if error_type is None:
                raise

    def evidence(self, output, captures=None):
        try:
            duration = float(subprocess.check_output(
                ['ffprobe', '-v', 'error', '-show_entries', 'format=duration',
                 '-of', 'default=noprint_wrappers=1:nokey=1', str(self.path)],
                timeout=10, text=True,
            ).strip())
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            raise RouteError(f'The Mini interaction recording cannot be read: {error}') from error
        ranges = [
            {'start_seconds': start, 'end_seconds': min(end, duration)}
            for start, end in self.intervals if start < duration
        ]
        if not ranges or len(ranges) != len(self.intervals):
            raise RouteError('The Mini recording did not cover every input interval')
        result = {'video': self.path.relative_to(output).as_posix(),
                  'video_ranges': ranges, 'actions': self.actions}
        brackets = {}
        for role, relative in (captures or {}).items():
            interval = self.captures.get((output / relative).resolve())
            if interval:
                start, end = max(0, interval[0]), min(duration, interval[1])
                if start < end:
                    brackets[role] = {'start_seconds': start, 'end_seconds': end}
        if brackets:
            result['capture_brackets'] = brackets
        return result
