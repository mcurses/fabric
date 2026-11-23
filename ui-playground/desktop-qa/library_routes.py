"""Run template-library cases through screenshots and real desktop input.

The window driver owns the desktop and the save loader. Give each route a fresh
fixture and implement capture(label)->local PNG path, push(*actions), and
type_text(value). Action
coordinates are pixels in that screenshot, before the driver's Quartz transform.
This module never opens Factorio or counts setup as case evidence.
"""

import csv
from dataclasses import dataclass
from difflib import SequenceMatcher
import io
import json
import math
from pathlib import Path
import re
import subprocess
import tempfile
import time


class RouteError(RuntimeError):
    pass


@dataclass(frozen=True)
class Box:
    left: int
    top: int
    right: int
    bottom: int

    @property
    def center(self):
        return (self.left + self.right) // 2, (self.top + self.bottom) // 2

    @property
    def width(self):
        return self.right - self.left

    @property
    def height(self):
        return self.bottom - self.top

    def clip(self, outer):
        return Box(max(self.left, outer.left), max(self.top, outer.top),
                   min(self.right, outer.right), min(self.bottom, outer.bottom))

    def contains(self, x, y):
        return self.left <= x < self.right and self.top <= y < self.bottom

    def geometry(self):
        if min(self.width, self.height) <= 0:
            raise RouteError('Screenshot region is empty')
        return f'{self.width}x{self.height}+{self.left}+{self.top}'


@dataclass(frozen=True)
class Label:
    text: str
    box: Box


@dataclass(frozen=True)
class Frame:
    path: Path
    bounds: Box


def normalized(text):
    return ' '.join(re.findall(r'[a-z0-9]+', text.casefold()))


def template_caption_forms(text):
    caption = normalized(text)
    forms = {caption}
    prefix = next((item for item in ('edit ', 'remove ') if caption.startswith(item)), '')
    name = caption[len(prefix):]
    if name.startswith('i '):
        # The tiny capital I can look like l or 1, or join the following word.
        suffix = name[2:]
        forms.update(prefix + alternate for alternate in (f'l {suffix}', f'l{suffix}', f'1 {suffix}', f'i{suffix}'))
    return forms


def union(boxes):
    return Box(min(b.left for b in boxes), min(b.top for b in boxes),
               max(b.right for b in boxes), max(b.bottom for b in boxes))


class Vision:
    """Recognize actual window captures, using the shared Vision executable when supplied."""

    def __init__(self, recognizer=None):
        self.recognizer = recognizer
        self.last_path = None
        self.last_labels = None

    def frame(self, path):
        output = subprocess.check_output(['magick', 'identify', '-ping', '-format', '%w %h', str(path)], timeout=8)
        width, height = map(int, output.split())
        return Frame(Path(path), Box(0, 0, width, height))

    def labels(self, frame, region, block=False):
        region = region.clip(frame.bounds)
        if self.recognizer and not block:
            if self.last_path != frame.path:
                result = json.loads(subprocess.check_output([str(self.recognizer),str(frame.path)], timeout=15))
                self.last_labels = [Label(row['text'], Box(row['x'],row['y'],row['x']+row['width'],row['y']+row['height']))
                                    for row in result if row['confidence'] >= .3]
                self.last_path = frame.path
            return [label for label in self.last_labels if region.contains(*label.box.center)]
        bitmap = subprocess.check_output([
            'magick', str(frame.path), '-crop', region.geometry(), '+repage', '-resize', '250%',
            '-colorspace', 'Gray', '-contrast-stretch', '0.5%x0.5%', 'png:-',
        ], timeout=12)
        result = subprocess.check_output(['tesseract', 'stdin', 'stdout', '--psm', '6' if block else '11', 'tsv'],
                                         input=bitmap, stderr=subprocess.DEVNULL, timeout=15)
        lines = {}
        for row in csv.DictReader(io.StringIO(result.decode()), delimiter='\t'):
            if row['level'] != '5' or not row.get('text', '').strip():
                continue
            left, top, width, height = [int(row[field]) for field in ('left', 'top', 'width', 'height')]
            box = Box(region.left + int(left / 2.5), region.top + int(top / 2.5),
                      region.left + int((left + width) / 2.5), region.top + int((top + height) / 2.5))
            key = tuple(row[field] for field in ('block_num', 'par_num', 'line_num'))
            lines.setdefault(key, []).append(Label(row['text'], box))
        return [Label(' '.join(word.text for word in words), union([word.box for word in words]))
                for words in lines.values()]

    def pixels(self, frame, region):
        if region.clip(frame.bounds) != region:
            raise RouteError('Map verification region is outside the screenshot')
        return subprocess.check_output(['magick', str(frame.path), '-crop', region.geometry(),
                                        '+repage', '-depth', '8', 'rgb:-'], timeout=10)

    def focused_labels(self, frame, region):
        crop = region.clip(frame.bounds)
        if not self.recognizer:
            return self.labels(frame, crop)
        with tempfile.TemporaryDirectory(prefix='fabric-ocr-') as directory:
            image = Path(directory) / 'crop.png'
            subprocess.run(['magick', str(frame.path), '-crop', crop.geometry(),
                            '+repage', '-resize', '250%', str(image)], check=True, timeout=8)
            found = json.loads(subprocess.check_output([str(self.recognizer), str(image)], timeout=10))
        labels = []
        for item in found:
            if item['confidence'] < .3:
                continue
            x, y, width, height = (item[key] / 2.5 for key in ('x', 'y', 'width', 'height'))
            labels.append(Label(item['text'], Box(round(crop.left + x), round(crop.top + y),
                                                 round(crop.left + x + width), round(crop.top + y + height))))
        return labels

    def difference(self, before, after, region):
        if before.bounds != after.bounds:
            raise RouteError('Map verification region or screenshot size changed during the case')
        original, updated = self.pixels(before, region), self.pixels(after, region)
        if not original or len(original) != len(updated):
            raise RouteError('Map verification crop is unreadable')
        return sum(abs(a - b) for a, b in zip(original, updated)) / len(original)

    def blue_mask(self, frame, region):
        bitmap = self.pixels(frame, region)
        if not bitmap or len(bitmap) % 3:
            raise RouteError('Underlay verification crop is unreadable')
        pixels = zip(bitmap[0::3], bitmap[1::3], bitmap[2::3])
        return bytes(b - r >= 22 and g - r >= 10 and b >= 45 for r,g,b in pixels)

    def underlay_coverage(self, frame, region):
        mask = self.blue_mask(frame, region)
        return sum(mask) / len(mask)


class LibraryRoute:
    TITLES = {'Collection': 600, 'Edit Template': 420, 'Edit Instance': 420, 'Show Usages': 440,
              'Edit Metadata': 380, 'Template Changes': 420, 'Template anchor': 320}

    def __init__(self, desktop, case, fixture, vision=None, sleep=time.sleep):
        self.desktop = desktop
        self.case = case
        self.fixture = fixture
        self.name = case['target']
        self.vision = vision or Vision()
        self.sleep = sleep
        self.scale = float(fixture['display_scale'])
        if self.scale <= 0:
            raise RouteError('Calibrate the remote Factorio UI display_scale first')
        self.serial = 0
        self.checks = []
        self.before = None
        self.action = None
        self.after = None
        self.settled = None

    def frame(self, label=None):
        if label is None:
            self.serial += 1
            label = f'check-{self.serial:03d}'
        return self.vision.frame(self.desktop.capture(label))

    def pointer(self, kind, position, *args):
        self.desktop.push((kind, position[0], position[1], *args))

    def key(self, name):
        self.desktop.push(('key', name))

    def label(self, frame, text, region=None, partial=False, block=False):
        needle = normalized(text)
        labels = self.vision.labels(frame, region or frame.bounds, block=block)
        found = [(entry, normalized(entry.text)) for entry in labels]
        exact = [entry for entry, phrase in found if phrase == needle or
                 (partial and f' {needle} ' in f' {phrase} ')]
        if exact:
            return exact[0] if len(exact) == 1 else None
        if len(needle) < 7:
            return None
        expected_words = needle.split()
        expected_numbers = re.findall(r'\d+', needle)
        probable = []
        for entry, phrase in found:
            words = phrase.split()
            candidates = [' '.join(words[i:i+len(expected_words)]) for i in range(len(words)-len(expected_words)+1)] if partial else [phrase]
            strength = max((SequenceMatcher(None, needle, candidate).ratio() for candidate in candidates
                            if re.findall(r'\d+', candidate) == expected_numbers), default=0)
            if strength >= .87:
                probable.append((strength, entry))
        probable.sort(key=lambda item: -item[0])
        if probable and (len(probable)==1 or probable[0][0]-probable[1][0] >= .08):
            return probable[0][1]
        return None

    def require(self, frame, text, region=None, partial=False):
        result = self.label(frame, text, region, partial)
        if not result:
            raise RouteError(f'{text!r} was not uniquely visible in {frame.path.name}')
        return result

    def focus_control(self, frame, text, region):
        result = self.label(frame, text, region)
        if result:
            return result
        matches = [label for label in self.vision.focused_labels(frame, region)
                   if normalized(label.text) == normalized(text)]
        if len(matches) != 1:
            raise RouteError(f'{text!r} was not uniquely visible in {frame.path.name}')
        return matches[0]

    def wait(self, text, region=None, partial=False, attempts=6, block=False, focused=False):
        for _ in range(attempts):
            frame = self.frame()
            result = self.label(frame, text, region, partial, block=block)
            if result:
                return frame, result
            if focused and region:
                needle = normalized(text)
                candidates = [label for label in self.vision.focused_labels(frame, region)
                              if normalized(label.text) == needle or
                              (partial and f' {needle} ' in f' {normalized(label.text)} ')]
                if len(candidates) == 1:
                    return frame, candidates[0]
            self.sleep(.28)
        raise RouteError(f'Timed out looking for the visible control {text!r}')

    def click_label(self, text, region=None, partial=False, block=False, focused=False):
        _, match = self.wait(text, region, partial, block=block, focused=focused)
        self.pointer('click', match.box.center)
        self.sleep(.14)

    def title(self, frame, title, focused_region=None):
        known_layout = focused_region or self.fixture.get('title_regions', {}).get(title)
        region = Box(*known_layout) if known_layout else Box(
            round(frame.bounds.width*.13), round(frame.bounds.height*.10),
            round(frame.bounds.width*.91), round(frame.bounds.height*.86),
        )
        found=self.label(frame,title,region)
        if found:
            return found
        expected = normalized(title)
        def title_text(label):
            words = normalized(label.text).split(' ', 1)
            return normalized(label.text) == expected or (len(words) == 2 and len(words[0]) == 1 and words[1] == expected)
        if not known_layout:
            possible = [label for label in self.vision.labels(frame, region) if title_text(label)]
            if len(possible) != 1:
                return None
            box = possible[0].box
            region = Box(box.left-round(7*self.scale), box.top-round(8*self.scale),
                         box.right+round(22*self.scale), box.bottom+round(8*self.scale))
        matches = [label for label in self.vision.focused_labels(frame, region) if title_text(label)]
        return matches[0] if len(matches)==1 else None

    def wait_title(self, title, focused_region=None):
        for _ in range(8):
            frame=self.frame()
            label=self.title(frame,title,focused_region) if focused_region is not None else self.title(frame,title)
            if label:
                return frame,label
            self.sleep(.30)
        raise RouteError(f'{title} title bar was not uniquely visible')

    def panel(self, frame, title, title_label=None):
        label = title_label or self.title(frame,title)
        if not label:
            raise RouteError(f'{title} title bar was not uniquely visible in {frame.path.name}')
        scale = self.scale
        return Box(round(label.box.left - 14 * scale), round(label.box.top - 11 * scale),
                   round(label.box.left + (self.TITLES[title] - 12) * scale), frame.bounds.bottom).clip(frame.bounds)

    def hover_tooltip(self, position, text, offsets=(0,)):
        for offset in offsets:
            dx,dy=offset if isinstance(offset,tuple) else (offset,0)
            x=position[0]+round(dx*self.scale)
            y=position[1]+round(dy*self.scale)
            self.pointer('move',(x,y))
            self.sleep(.75)
            frame=self.frame()
            area=Box(max(0,x-300),max(0,y-100),min(frame.bounds.right,x+360),min(frame.bounds.bottom,y+120))
            if self.label(frame,text,area,partial=True):
                return (x,y),frame
            forms = template_caption_forms(text)
            compact = {form.replace(' ', '') for form in forms}
            phrases = {' ' + form + ' ' for form in forms}
            for tooltip in (Box(x+12, y+10, x+202, y+62), Box(x-220, y+9, x-4, y+65),
                            Box(x-85, y-55, x+255, y+91)):
                crop = tooltip.clip(frame.bounds)
                if crop.width > 0 and crop.height > 0 and any(
                    normalized(label.text).replace(' ', '') in compact or
                    any(phrase in ' ' + normalized(label.text) + ' ' for phrase in phrases)
                    for label in self.vision.focused_labels(frame, crop)
                ):
                    return (x,y),frame
        raise RouteError(f'Cannot verify the {text} icon at its calibrated position')

    def click_tooltip(self, position, text, offsets=(0,)):
        point,_=self.hover_tooltip(position,text,offsets)
        self.pointer('click',point)
        self.sleep(.16)

    def close(self, title, offsets=(0,-8,8), focused_region=None):
        frame, label = self.wait_title(title, focused_region)
        panel = self.panel(frame, title, label)
        position=(round(panel.right - 29 * self.scale), label.box.center[1])
        self.click_tooltip(position,'Close',offsets)
        for _ in range(5):
            frame = self.frame()
            visible = self.title(frame, title, focused_region) if focused_region is not None else self.title(frame, title)
            if not visible:
                return
            self.sleep(.18)
        raise RouteError(f'{title} remained open after its visible Close control was clicked')

    def sidebar(self, frame):
        left = Box(*self.fixture.get('sidebar_region', [
            0, round(frame.bounds.height * .12), round(frame.bounds.width * .20), frame.bounds.height,
        ]))
        library = self.focus_control(frame,'View Template Library',left)
        header = Box(left.left, max(left.top, library.box.top - round(86*self.scale)),
                     left.right, library.box.top)
        heading = self.label(frame,'Fabric',header,partial=True) or self.focus_control(frame,'Fabric',header)
        return Box(max(0,heading.box.left-round(30*self.scale)),heading.box.top,
                   round(heading.box.left+216*self.scale),
                   min(frame.bounds.bottom,round(heading.box.top+285*self.scale)))

    def ensure_editor(self):
        frame=self.frame()
        upper_left=Box(0,0,round(frame.bounds.width*.24),round(frame.bounds.height*.38))
        if not self.label(frame,'Map editor',upper_left):
            editor = self.title(frame, 'Edit Instance')
            if editor and editor.box.left < frame.bounds.width * .32:
                panel = self.panel(frame, 'Edit Instance')
                grab = panel.center[0], editor.box.center[1]
                destination = round(frame.bounds.width * .71), grab[1]
                self.desktop.push(('drag', *grab, *destination))
                moved, editor = self.wait_title('Edit Instance')
                if editor.box.left < moved.bounds.width * .32:
                    raise RouteError('The native Map editor would cover the Fabric title bar')
                frame = moved
            sidebar=self.sidebar(frame)
            library = self.focus_control(frame, 'View Template Library', sidebar)
            edit_area = Box(max(0, sidebar.left-round(12*self.scale)), library.box.top+round(63*self.scale),
                            sidebar.right+round(25*self.scale), library.box.top+round(166*self.scale))
            edit = self.focus_control(frame, 'Edit on Map', edit_area)
            self.pointer('click',edit.box.center)
            self.wait('Map editor',upper_left)

    def open_library(self):
        frame = self.frame()
        if self.title(frame, 'Edit Instance'):
            self.close('Edit Instance')
            frame = self.frame()
            if self.title(frame, 'Edit Instance'):
                raise RouteError('Edit Instance would cover part of Collection')
        library = self.focus_control(frame,'View Template Library',self.sidebar(frame))
        self.pointer('click', library.box.center)
        self.wait_title('Collection')

    def card_captions(self, labels):
        captions = [(normalized(entry.text), entry.box) for entry in labels]
        # Card labels can wrap across two or three lines in a single column.
        for entry in labels:
            if not normalized(entry.text):
                continue
            below = [other for other in labels if 0 < other.box.top - entry.box.top < 32 * self.scale
                     and abs(other.box.center[0] - entry.box.center[0]) < 23 * self.scale]
            parts = [entry]
            for other in sorted(below, key=lambda item: item.box.top)[:2]:
                parts.append(other)
                phrase = normalized(' '.join(part.text for part in parts))
                captions.append((phrase, union([part.box for part in parts])))
        return captions

    def card_body(self, panel):
        return Box(panel.left, round(panel.top + 36 * self.scale), panel.right,
                   min(panel.bottom, round(panel.top + 455 * self.scale)))

    def exact_card_matches(self, captions, needle):
        names = template_caption_forms(needle)
        matches = [box for name, box in captions if name in names]
        if len(matches) < 2:
            return matches
        # A full card name and the first line of a longer neighboring name can
        # have identical text. Drop a prefix only when its continuation is visible.
        return [match for match in matches if not any(
            name.startswith(needle + ' ') and box.top == match.top and box.bottom > match.bottom
            and box.contains(*match.center) for name, box in captions)]

    def scroll_cards(self, frame, body):
        track = Box(body.right-round(38*self.scale), body.top, body.right-round(12*self.scale), body.bottom)
        pixels = self.vision.pixels(frame, track)
        columns = []
        for x in range(track.width):
            start = None
            for y in range(track.height + 1):
                index = (y*track.width+x)*3
                rgb = pixels[index:index+3] if y < track.height else b''
                gray = len(rgb) == 3 and 100 < rgb[0] < 200 and max(rgb)-min(rgb) < 10
                if gray and start is None:
                    start = y
                if not gray and start is not None:
                    if y-start > round(44*self.scale):
                        columns.append((y-start, track.left+x, start, y))
                    start = None
        if not columns:
            raise RouteError('The Collection scrollbar thumb is not visible')
        longest = max(item[0] for item in columns)
        runs = sorted(item for item in columns if item[0] == longest)
        _, x, top, bottom = runs[len(runs)//2]
        y = track.top + (top+bottom)//2
        if track.height-bottom < round(10*self.scale):
            return False
        self.desktop.push(('drag', x, y, x, y+round(38*self.scale)), ('move', *body.center))
        return True

    def card(self, allow_scroll=True, exact_only=False):
        needle = normalized(self.name)
        for _ in range(10 if allow_scroll else 1):
            frame = self.frame()
            panel = self.panel(frame, 'Collection')
            body = self.card_body(panel)
            captions = self.card_captions(self.vision.labels(frame, body))
            exact = self.exact_card_matches(captions, needle)
            if len(exact) != 1:
                focused = self.card_captions(self.vision.focused_labels(frame, body))
                exact = self.exact_card_matches(focused, needle)
            if len(exact) == 1:
                return frame, panel, exact[0]
            if not exact and not exact_only:
                ranked = sorted(((SequenceMatcher(None,needle,name).ratio(),box) for name,box in captions if name),
                                key=lambda entry:-entry[0])
                if ranked and ranked[0][0]>=.88 and (len(ranked)==1 or ranked[0][0]-ranked[1][0]>=.07):
                    return frame,panel,ranked[0][1]
            if not allow_scroll or len(exact) > 1:
                break
            if not self.scroll_cards(frame, body):
                break
            self.sleep(.15)
        raise RouteError(f'Cannot locate a unique Collection card for {self.name!r}')

    def category_witness(self, frame, panel, card):
        names = self.fixture.get('category_counts', {})
        expected = normalized(self.case['setup']['category'])
        known = {f'{normalized(name)} {count}': normalized(name) for name, count in names.items()}
        body = self.card_body(panel)
        column = Box(body.left, body.top, min(body.right, body.left + round(184 * self.scale)),
                     min(body.bottom, card.top))
        headings = [(label.box.top, known[phrase]) for label in self.vision.focused_labels(frame, column)
                    for phrase in [normalized(label.text)] if phrase in known
                    and card.top - label.box.top < 133 * self.scale]
        if not headings or max(headings)[1] != expected:
            raise RouteError('The exact card and its nearest preceding category count are not both visible')
        count = names[self.case['setup']['category']]
        return f'{self.name} is below {self.case["setup"]["category"]} with {count} template cards.'

    def card_icon(self, caption):
        return caption.center[0], round(caption.top - 25 * self.scale)

    def visible_card_icon(self):
        point = self.fixture.get('card_point')
        if point:
            frame,_ = self.wait_title('Collection')
            panel = self.panel(frame,'Collection')
            if not panel.contains(*point):
                raise RouteError('The calibrated card is outside the live Collection')
            return panel, tuple(point)
        _, panel, caption = self.card()
        return panel, self.card_icon(caption)

    def open_template(self):
        self.open_library()
        panel, position = self.visible_card_icon()
        if not panel.contains(*position):
            raise RouteError('Template icon is outside the Collection window')
        self.click_tooltip(position,'Edit '+self.name,((0,0),(0,-12),(0,12),(0,-24)))
        frame, _ = self.wait_title('Edit Template')
        root = self.panel(frame, 'Edit Template')
        self.require_template_subject(frame, root)
        return root

    def require_template_subject(self, frame, panel):
        region = Box(panel.left, panel.top+round(27*self.scale),
                     panel.right, panel.top+round(86*self.scale))
        category = self.case['setup'].get('category')
        captions = template_caption_forms(self.name)
        if category:
            captions.update(template_caption_forms(f'{self.name} {category}'))
        candidates = [label for label in self.vision.labels(frame, region) if normalized(label.text) in captions]
        if len(candidates) != 1:
            candidates = [label for label in self.vision.focused_labels(frame, region) if normalized(label.text) in captions]
        if len(candidates) == 1:
            return candidates[0]
        return self.require(frame, self.name, panel, partial=True)

    def icon(self, title, k, tooltip):
        frame, label = self.wait_title(title)
        panel = self.panel(frame, title)
        position = (round(panel.right - (29 + k * 27) * self.scale), label.box.center[1])
        self.click_tooltip(position,tooltip,(0,-8,8))

    def witness(self, message):
        self.checks.append(message)

    def evidence(self):
        if self.action is None:
            self.action = self.frame('action')
        if self.after is None:
            self.after = self.frame('after')

    def read_map_region(self, field):
        value = self.fixture.get(field)
        if not value or len(value) != 4:
            raise RouteError(f'Fixture needs an unobstructed {field} pixel rectangle')
        return Box(*value)

    def get_editor_lamp(self):
        self.key('e')
        frame = self.frame()
        dialog = Box(round(frame.bounds.width*.25), round(frame.bounds.height*.10),
                     round(frame.bounds.width*.81), round(frame.bounds.height*.82))
        _, items = self.wait('Items', dialog, focused=True)
        search = (items.box.left + round(382*self.scale), items.box.center[1])
        self.click_tooltip(search, 'Search', (0,-6,6))
        self.desktop.type_text('Lamp')
        field = Box(items.box.left, items.box.top - round(12*self.scale),
                    items.box.left + round(410*self.scale), items.box.bottom + round(15*self.scale))
        self.wait('Lamp', field, focused=True)
        candidate = (items.box.left + round(35*self.scale), items.box.center[1] + round(128*self.scale))
        self.pointer('move', candidate)
        self.sleep(.65)
        tooltip = Box(candidate[0] - round(25*self.scale), candidate[1] - round(25*self.scale),
                      min(frame.bounds.right, candidate[0] + round(500*self.scale)),
                      min(frame.bounds.bottom, candidate[1] + round(200*self.scale)))
        self.focus_control(self.frame(), 'Lamp', tooltip)
        self.pointer('click', candidate)
        close = (items.box.left + round(415*self.scale), items.box.center[1])
        self.pointer('click', close)
        heading = Box(items.box.left-round(12*self.scale), items.box.top-round(8*self.scale),
                      items.box.right+round(18*self.scale), items.box.bottom+round(8*self.scale))
        for _ in range(5):
            frame = self.frame()
            if not any(normalized(label.text) == 'items' for label in self.vision.focused_labels(frame, heading)):
                return
            self.sleep(.18)
        raise RouteError('The native editor Items panel remained open')

    def add_lamp(self, region=None):
        region = region or self.read_map_region('lamp_region')
        clean = self.frame()
        world = Box(*self.fixture['playfield'])
        if not world.contains(*region.center) or region.clip(clean.bounds) != region:
            raise RouteError('Reserved lamp site is outside the visible map')
        self.get_editor_lamp()
        self.key(self.fixture.get('lamp_key','1'))
        self.pointer('move', region.center)
        self.sleep(.22)
        self.pointer('click', region.center)
        self.sleep(.24)
        occupied = self.frame()
        self.focus_control(occupied, 'Lamp', self.inspector(occupied))
        if self.vision.difference(clean, occupied, region) < self.fixture.get('map_change_minimum', 4.0):
            raise RouteError('The small lamp did not visibly change its calibrated footprint')
        return occupied, region

    def inspector(self, frame):
        return Box(round(frame.bounds.width*.84), round(frame.bounds.height*.15),
                   frame.bounds.right, round(frame.bounds.height*.86))

    def review(self, root):
        frame, title = self.wait_title('Edit Template')
        root = self.panel(frame, 'Edit Template', title)
        top = Box(root.left, root.top + round(38*self.scale), root.right, root.top + round(93*self.scale))
        self.click_label('View Changes', top, partial=True, focused=True)
        frame, _ = self.wait_title('Template Changes')
        return self.panel(frame, 'Template Changes')

    def review_controls(self, panel):
        return Box(panel.left, panel.top, panel.right, min(panel.bottom, panel.top+round(245*self.scale)))

    def publish_lamp_marker(self, root, version):
        self.add_lamp()
        panel = self.review(root)
        controls = self.review_controls(panel)
        self.wait('Added', controls, partial=True, focused=True)
        self.click_label('Stitch into Template', controls, partial=True, focused=True)
        self.wait('No changes', controls, focused=True)
        return panel, version+1

    def metadata(self, root):
        frame = self.frame()
        subject = Box(root.left, root.top + round(28*self.scale), root.right,
                      root.top + round(69*self.scale))
        expected = f'{self.name} {self.case["setup"]["category"]}'
        name = self.focus_control(frame, expected, subject)
        position = (round(name.box.right + 10 * self.scale), name.box.center[1])
        self.click_tooltip(position,'Edit name and category',(0,-10,-20,10))
        ready, _ = self.wait_title('Edit Metadata')
        return self.panel(ready, 'Edit Metadata')

    def rename(self, save):
        panel = self.metadata(self.open_template())
        frame=self.frame()
        field = Box(panel.left, panel.top + round(43*self.scale), panel.right,
                    panel.top + round(105*self.scale))
        current=self.focus_control(frame,self.name,field)
        # Clicking the field beyond its current text moves the insertion point
        # to the end without platform-dependent text-selection shortcuts.
        self.pointer('click',(round(panel.right-36*self.scale),current.box.center[1]))
        self.desktop.type_text(' [QA]')
        renamed = self.name + ' [QA]'
        self.action = self.frame('action')
        self.focus_control(self.action, renamed, field)
        if save:
            save_button = self.focus_control(self.action, 'Save', panel)
            self.pointer('click', save_button.box.center)
            frame, _ = self.wait_title('Edit Template')
            self.require(frame, renamed, self.panel(frame, 'Edit Template'), partial=True)
            self.witness(f'Edit Template displays the saved name {renamed}.')
            self.name = renamed
            self.close('Edit Template')
            self.open_library()
            _, collection, card = self.card(exact_only=True)
            self.after = self.frame('after')
            self.panel(self.after, 'Collection')
            self.witness(self.category_witness(self.after, collection, card))
        else:
            self.close('Edit Metadata')
            self.after = self.frame('after')
            self.require(self.after, self.name, self.panel(self.after, 'Edit Template'), partial=True)
            if self.label(self.after, 'Edit Metadata') or self.label(self.after, renamed, panel, partial=True):
                raise RouteError('Metadata cancel left its prompt or draft name visible')
            self.witness('Cancel closes Edit Metadata and preserves the original name.')

    def browse(self, action):
        self.open_library()
        if action == 'card-tooltip':
            panel, position = self.visible_card_icon()
            _, self.action = self.hover_tooltip(position,'Edit '+self.name,((0,0),(0,-12),(0,12),(0,-24)))
            self.pointer('move', (panel.left + 10, panel.top + 10))
            self.witness('Exact card tooltip is visible above the named icon.')
        elif action == 'category':
            _, panel, card = self.card(exact_only=True)
            self.action = self.frame('action')
            self.witness(self.category_witness(self.action, panel, card))
        else:
            _, panel, card = self.card(exact_only=True)
            self.action = self.frame('action')
            self.panel(self.action, 'Collection')
            self.category_witness(self.action,panel,card)
            self.close('Collection')
            closed = self.frame()
            if self.title(closed,'Collection') or self.title(closed,'Edit Template'):
                raise RouteError('Closing Collection did not leave the workspace without an editor')
            self.open_library()
            _, panel, card = self.card(exact_only=True)
            self.after = self.frame('after')
            if self.title(self.after,'Edit Template'):
                raise RouteError('Reopening Collection opened an unintended template editor')
            self.witness(self.category_witness(self.after,panel,card)+' No template editor opened.')
        if self.after is None:
            self.after = self.frame('after')
        self.panel(self.after, 'Collection')

    def clear_lamp_site(self, root):
        region = self.read_map_region('lamp_region')
        if root.contains(*region.center):
            _, title = self.wait_title('Edit Template')
            x = round(title.box.left + 196*self.scale)
            y = title.box.center[1]
            destination = round(self.fixture['playfield'][2] * (.72 if region.center[0] < x else .31))
            # Give Factorio time to update the hovered window before the press.
            self.pointer('move', (x, y))
            self.sleep(.12)
            self.desktop.push(('drag',x,y,destination,y))
            left = title.box.left + destination - x
            title_region = [left-round(84*self.scale), y-round(35*self.scale),
                            left+title.box.width+round(56*self.scale), y+round(23*self.scale)]
            moved, title = self.wait_title('Edit Template', title_region)
            root = self.panel(moved,'Edit Template',title)
            if root.contains(*region.center):
                raise RouteError('Edit Template still covers the calibrated Lamp tile')
        return root

    def draft(self, action):
        editions = self.fixture.get('published_versions', [])
        needs_marker = action == 'discard' and len(editions) == 1
        if action == 'discard' and (not editions or needs_marker and not self.fixture.get('discard_lamp_region')):
            raise RouteError('Discard needs the pinned current version and a separate clear Lamp tile for its visible marker publication')
        self.ensure_editor()
        root = self.clear_lamp_site(self.open_template())
        discard_region = None
        if needs_marker:
            panel, published = self.publish_lamp_marker(root, editions[0])
            self.before = self.frame('publication-before-discard')
            self.focus_control(self.before, f'Version {published}', self.review_controls(panel))
            title_area = [panel.left, panel.top, panel.right, panel.top+round(43*self.scale)]
            self.close('Template Changes', focused_region=title_area)
            editions = [editions[0],published]
            discard_region = self.read_map_region('discard_lamp_region')
            self.pointer('move', discard_region.center)
            self.sleep(.28)
            empty = self.frame('second-lamp-site-before-edit')
            labels = self.vision.focused_labels(empty, self.inspector(empty))
            if any(normalized(label.text) == 'lamp' for label in labels):
                raise RouteError('The separate discard site already displays a Lamp')
        occupied, region = self.add_lamp(discard_region)
        panel = self.review(root)
        controls = self.review_controls(panel)
        frame, added = self.wait('Added', controls, partial=True, focused=True)
        subject = Box(panel.left, panel.top+round(28*self.scale), panel.right, added.box.top)
        self.focus_control(frame, self.name, subject)
        change_row = Box(panel.left, added.box.top-round(8*self.scale),
                         added.box.right+round(56*self.scale), added.box.bottom+round(8*self.scale))
        if action == 'review-draft':
            self.pointer('move', added.box.center)
            self.sleep(.28)
            self.action = self.frame('action')
            self.focus_control(self.action, 'Added', change_row)
            if self.vision.difference(occupied, self.action, region) < self.fixture.get('map_change_minimum', 4.0):
                raise RouteError('No visible change-review highlight appeared at the lamp footprint')
            self.pointer('move', (panel.left + 10, panel.top + 10))
            self.witness('The exact Added row and its highlighted map site were visible together.')
            return
        self.action = self.frame('action')
        self.focus_control(self.action, 'Added', change_row)
        reopen = action == 'commit' and self.fixture.get('verify_commit_reopen')
        if action == 'discard':
            self.focus_control(self.action, f'Version {editions[-1]}', controls)
        self.click_label('Stitch into Template' if action == 'commit' else 'Discard Changes',
                         controls, partial=True, focused=True)
        self.wait('No changes', controls, focused=True)
        self.pointer('move', region.center)
        self.sleep(.38)
        self.after = self.frame('after')
        self.focus_control(self.after, 'No changes', controls)
        inspector = self.vision.focused_labels(self.after, self.inspector(self.after))
        lamp = any(normalized(label.text) == 'lamp' for label in inspector)
        if lamp != (action == 'commit'):
            raise RouteError('The map inspector disagrees with the expected commit or discard outcome')
        if action == 'discard':
            self.focus_control(self.after, f'Version {editions[-1]}', controls)
            self.witness(f'The Lamp and Added row cleared while Version {editions[-1]} remained selected.')
        else:
            self.witness('The draft is clean and the physical Lamp remained after publication.')
            if reopen:
                self.verify_published_reopen(region)

    def return_to_world(self, starting_frame):
        playfield = Box(*self.fixture['playfield'])
        top = Box(playfield.left+4, playfield.top,
                  playfield.left+round(420*self.scale), playfield.top+round(112*self.scale))
        self.click_label('World', top, focused=True)
        bounds = starting_frame.bounds
        status = Box(round(bounds.width*.84), round(bounds.height*.30),
                     bounds.right, round(bounds.height*.47))
        frame, _ = self.wait(self.fixture.get('world_title', 'Instance 1'), status, partial=True, focused=True)
        if self.title(frame, 'Edit Template') or self.title(frame, 'Template Changes'):
            raise RouteError('World switch did not dismiss the template editor and review')
        return frame

    def verify_published_reopen(self, region):
        published = self.fixture['original_version'] + 1
        panel = self.panel(self.after, 'Template Changes')
        self.focus_control(self.after, f'Version {published}', self.review_controls(panel))
        self.settled = self.after
        self.return_to_world(self.after)
        self.frame('world-after-publish')
        self.ensure_editor()
        root = self.clear_lamp_site(self.open_template())
        self.pointer('move', region.center)
        self.sleep(.38)
        reopened = self.frame('clean-reopen-original-lamp')
        status = Box(root.left+round(260*self.scale), root.top+round(30*self.scale),
                     root.right-round(8*self.scale), root.top+round(61*self.scale))
        self.focus_control(reopened, '0 pending changes', status)
        self.focus_control(reopened, 'Lamp', self.inspector(reopened))

        # View Changes becomes available only while a draft exists.
        probe = self.read_map_region('discard_lamp_region')
        self.pointer('move', probe.center)
        self.sleep(.38)
        empty = self.frame('second-lamp-site-before-reopen-edit')
        if self.label(empty, 'Lamp', self.inspector(empty)):
            raise RouteError('The separate reopen probe site already contains a Lamp')
        occupied, _ = self.add_lamp(probe)
        panel = self.review(root)
        controls = self.review_controls(panel)
        draft, _ = self.wait('Added', controls, partial=True, focused=True)
        self.focus_control(draft, f'Version {published}', controls)
        self.click_label('Discard Changes', controls, partial=True, focused=True)
        self.wait('No changes', controls, focused=True)
        self.pointer('move', probe.center)
        self.sleep(.38)
        cleared = self.frame('second-lamp-site-after-reopen-discard')
        added_difference = self.vision.difference(empty, occupied, probe)
        remaining_difference = self.vision.difference(empty, cleared, probe)
        if (self.label(cleared, 'Lamp', self.inspector(cleared))
            or remaining_difference > max(1, added_difference*.30)):
            raise RouteError('Discard left the temporary second Lamp in the reopened template')
        self.pointer('move', region.center)
        self.sleep(.38)
        self.after = self.frame('reopened-published-version')
        self.focus_control(self.after, f'Version {published}', controls)
        self.focus_control(self.after, 'No changes', controls)
        self.focus_control(self.after, 'Lamp', self.inspector(self.after))
        self.witness(f'After returning to World and reopening {self.name} through Collection, '
                     f'Version {published} and the original Lamp remained. Discard removed only the temporary second Lamp.')

    def version(self, action):
        prepped = self.fixture.get('published_versions', [])
        self.ensure_editor()
        root = self.open_template()
        if len(prepped) < 2:
            original = self.fixture.get('original_version')
            if original is None or action == 'checkout':
                raise RouteError('Load a fixture with prior publications or its current source version')
            root = self.clear_lamp_site(root)
            panel, published = self.publish_lamp_marker(root, original)
            prepped = [original,published]
        else:
            panel = self.review(root)
        self.before = self.frame('before-version-list')
        current = f'Version {prepped[-1]}'
        previous = f'Version {prepped[-2]}'
        picker = self.focus_control(self.before, current, self.review_controls(panel))
        self.pointer('click', picker.box.center)
        self.action = self.frame('action')
        x, y = picker.box.center
        dropdown = Box(max(panel.left, x-round(80*self.scale)), max(panel.top, y-round(98*self.scale)),
                       min(panel.right, x+round(80*self.scale)), min(panel.bottom, y+round(98*self.scale)))
        previous_option = self.version_option(self.action, picker, dropdown, previous)
        if not previous_option or not self.version_option(self.action, picker, dropdown, current):
            raise RouteError('The open picker does not show the fixture’s current and prior versions')
        if action == 'checkout':
            self.pointer('click', previous_option.box.center)
            self.click_label('Load into draft', panel)
            self.wait('Deleted', panel, partial=True)
            self.witness('Loading the earlier publication changes the draft from the current saved marker.')
        else:
            title_area = [panel.left, panel.top, panel.right, panel.top+round(43*self.scale)]
            title = self.title(self.action, 'Template Changes', title_area)
            if not title:
                raise RouteError('The Template Changes title vanished when the picker opened')
            self.pointer('click', title.box.center)
            self.after = self.frame('after')
            if self.version_option(self.after, picker, dropdown, previous):
                raise RouteError('Version dropdown did not close without a selection')
            self.focus_control(self.after, current, self.review_controls(panel))
            self.witness('The current and prior versions were listed and the selected version stayed unchanged.')

    def version_option(self, frame, picker, dropdown, name):
        matches = [label for label in self.vision.focused_labels(frame, dropdown)
                   if normalized(label.text) == normalized(name)]
        return matches[0] if len(matches) == 1 else None

    def anchor(self):
        root = self.open_template()
        setup = self.case['setup']['anchor_row']
        label = 'Template anchor' if setup == 'existing Template anchor' else 'Slot 1'
        if setup.startswith('use + Add a Slot') and not self.fixture.get('inactive_slot_prepared'):
            self.click_label('Add a Slot', root, partial=True)
        ready, row = self.wait(label, root, partial=True)
        row_region = Box(root.left, max(root.top, row.box.top - round(8 * self.scale)), root.right,
                         min(ready.bounds.bottom, row.box.bottom + round(10 * self.scale)))
        button = 'Select anchor' if self.label(ready, 'Select anchor', row_region) else 'Change anchor'
        self.click_label(button, row_region)
        prompt = 'Template anchor' if label == 'Template anchor' else 'Slot 1 anchor'
        frame, _ = self.wait('Click an owned entity in this template.', partial=True)
        self.action = self.frame('action')
        instructions = self.require(frame, 'Click an owned entity in this template.', partial=True)
        heading_region = Box(max(0, instructions.box.left - 20), max(0, instructions.box.top - round(55 * self.scale)),
                             min(frame.bounds.right, instructions.box.left + round(310 * self.scale)), instructions.box.top)
        title = self.require(frame, prompt, heading_region)
        position=(round(instructions.box.right+3*self.scale),title.box.center[1])
        self.click_tooltip(position,'Close',(0,-9,9,-18,18))
        self.after = self.frame('after')
        if self.label(self.after, 'Click an owned entity in this template.', partial=True):
            raise RouteError('The anchor prompt did not close')
        self.require(self.after, button, row_region)
        self.witness('Anchor selection prompt closes and its original selection affordance returns.')

    def navigate(self, action):
        if action == 'underlay':
            self.ensure_editor()
        root = self.open_template()
        if action == 'focus':
            self.action = self.frame('action')
            self.require_template_subject(self.action, root)
            self.witness('Clicking the exact Collection card opened its Edit Template panel.')
        elif action == 'usages':
            self.icon('Edit Template', 2, 'Show Usages')
            self.action = self.frame('action')
            panel = self.panel(self.action, 'Show Usages')
            subject = Box(panel.left, panel.top+round(28*self.scale), panel.right,
                          panel.top+round(70*self.scale))
            self.focus_control(self.action, self.name, subject)
            detail = Box(panel.left, subject.bottom, panel.right,
                         min(panel.bottom, panel.top+round(495*self.scale)))
            labels = self.vision.focused_labels(self.action, detail)
            sections = {'world instances', 'templates'}
            headings = [label for label in labels if normalized(label.text) in sections]
            rows = [label for label in labels if len(normalized(label.text)) > 2
                    and normalized(label.text) not in sections
                    and any(label.box.top > heading.box.bottom for heading in headings)]
            if not rows and not any(normalized(label.text) == 'no usages yet' for label in labels):
                raise RouteError('The usage rows or the explicit empty state are missing')
            self.close('Show Usages')
            self.after = self.frame('after')
            self.panel(self.after,'Edit Template')
            if self.label(self.after, 'Show Usages'):
                raise RouteError('Show Usages remained open')
            self.witness('The precise template usages dialog closes without closing Edit Template.')
        elif action == 'underlay':
            region = self.read_map_region('underlay_region')
            self.pointer('move', (root.left + 12, root.top + 12))
            self.before = self.frame('before-underlay')
            original = self.vision.underlay_coverage(self.before, region)
            self.icon('Edit Template', 1, 'Toggle preview underlay')
            self.pointer('move', (root.left + 12, root.top + 12))
            self.action = self.frame('action')
            toggled = self.vision.underlay_coverage(self.action, region)
            change = original - toggled if self.fixture['underlay_enabled'] else toggled - original
            if change < self.fixture.get('underlay_change_minimum', .012):
                raise RouteError('The template fixture has no visible underlay change at the calibrated region')
            self.icon('Edit Template', 1, 'Toggle preview underlay')
            self.pointer('move', (root.left + 12, root.top + 12))
            self.after = self.frame('after')
            restored = self.vision.underlay_coverage(self.after, region)
            if abs(original - restored) > change * .30:
                raise RouteError('Second toggle did not restore the original underlay')
            self.witness(f'Blue underlay returned to its starting coverage ({original:.1%}, {toggled:.1%}, {restored:.1%}).')
        elif action == 'metadata-dimensions':
            panel = self.metadata(root)
            self.pointer('move', (panel.left + 12, panel.top + 12))
            self.sleep(.25)
            self.action = self.frame('action')
            dimensions = self.fixture.get('dimensions', '160 × 160')
            width, height = re.findall(r'\d+', dimensions)
            size = re.compile(rf'(?<!\d){width}\s*[×x]\s*{height}(?!\d)', re.IGNORECASE)
            lines = self.vision.focused_labels(self.action, panel)
            if not any(size.search(line.text) and 'origin template' in normalized(line.text) for line in lines):
                raise RouteError('The saved dimensions and Origin Template were not visible on the same layout line')
            self.close('Edit Metadata')
            self.witness('Edit Metadata shows the origin label and its dimensions.')
        elif action in {'world-return', 'close-editor'}:
            self.action = self.frame('action')
            self.panel(self.action,'Edit Template')
            if action == 'world-return':
                self.return_to_world(self.action)
            else:
                self.close('Edit Template')
            self.open_library()
            self.card()
            self.after = self.frame('after')
            self.panel(self.after, 'Collection')
            self.witness('The editor closes or returns to the world; the original Collection card remains usable.')
        else:
            raise RouteError(f'Unknown template-library action {action!r}')

    def run(self):
        if self.case['family'] != 'template-library':
            raise RouteError('Template-library driver received another case family')
        self.before = self.frame('before')
        if self.title(self.before, 'Collection') or self.title(self.before, 'Edit Template'):
            raise RouteError('Load a clean case checkpoint before pressing any input')
        action = self.case['action']
        if action in {'card-tooltip', 'category', 'reopen-library'}:
            self.browse(action)
        elif action in {'metadata-save', 'metadata-cancel'}:
            self.rename(action == 'metadata-save')
        elif action in {'commit', 'discard', 'review-draft'}:
            self.draft(action)
        elif action in {'version-list', 'checkout'}:
            self.version(action)
        elif action == 'cancel-anchor':
            self.anchor()
        else:
            self.navigate(action)
        self.evidence()
        captures = {'before': str(self.before.path), 'action': str(self.action.path), 'after': str(self.after.path)}
        if self.settled:
            captures['settled'] = str(self.settled.path)
        return {'checks': self.checks, 'captures': captures}


def library_route(desktop, case, fixture, vision=None):
    if fixture.get('library_scoped_ocr'):
        from library_text import ScopedLibraryRoute
        return ScopedLibraryRoute(desktop, case, fixture, vision)
    return LibraryRoute(desktop, case, fixture, vision)


def run_library_case(desktop, case, fixture, vision=None):
    return library_route(desktop, case, fixture, vision).run()


def calibrated_fixture(case, prepared, playfield, display_scale, *, camera_center=None, pixels_per_tile=11.2):
    """Translate a headlessly measured clear tile to this Mini window's frame.

    W.focus_template opens the template at game zoom .35, which is 11.2px per
    tile at native screenshot resolution. Override the projection only after
    verifying the focused preview in an actual Mini screenshot.
    """
    template_id = str(case['setup']['template_id'])
    source = prepared['templates'].get(template_id)
    if not source or source['name'] != case['target']:
        raise RouteError('Calibrated fixture identifies a different template')
    world = Box(*playfield)
    camera = camera_center or world.center
    fields = dict(source)
    categories = {}
    for fixture in prepared.get('fixtures', []):
        setup = fixture['setup']
        if fixture['family'] == 'template-library':
            categories[setup['template_id']] = setup['category']
    counts = {category: sum(name == category for name in categories.values()) for category in set(categories.values())}
    fields.update(display_scale=display_scale, playfield=playfield, lamp_key='1', category_counts=counts)
    for label, offset, radius in [('lamp_region', source.get('lamp_offset'), 12),
                                  ('underlay_region', source.get('underlay_offset'), 21)]:
        if offset:
            radius = round(radius * pixels_per_tile / 11.2)
            x = round(camera[0] + offset['x'] * pixels_per_tile)
            y = round(camera[1] + offset['y'] * pixels_per_tile)
            region = Box(x - radius, y - radius, x + radius, y + radius)
            if world.clip(region) == region:
                fields[label] = [region.left, region.top, region.right, region.bottom]
    return fields


def calibrate_library_desktop(desktop, case, manifest, calibration, vision=None):
    """Bind a prepared library setup to a fresh capture before issuing inputs."""
    vision = vision or Vision(recognizer=calibration.get('recognizer'))
    frame = vision.frame(desktop.capture('fixture-calibration'))
    template_id = str(case['setup']['template_id'])
    options = dict(calibration.get('library', {}))
    options.update(options.get('templates', {}).get(template_id, {}))
    configured_size = options.get('capture_size', calibration.get('capture_size'))
    if configured_size and list(configured_size) != [frame.bounds.width, frame.bounds.height]:
        raise RouteError(f'Library screenshot size changed: {frame.bounds.width}×{frame.bounds.height}')

    playfield = options.get('playfield', calibration.get('playfield'))
    if playfield is None:
        playfield = [0, 0, frame.bounds.width, frame.bounds.height]
    viewport = Box(*playfield)
    if viewport.clip(frame.bounds) != viewport or min(viewport.width, viewport.height) <= 0:
        raise RouteError('Library playfield does not fit the live screenshot')
    scale = options.get('display_scale', calibration.get('display_scale'))
    pixels = options.get('pixels_per_tile', 11.2)
    if not all(isinstance(value, (int, float)) and math.isfinite(value) and value > 0
               for value in (scale, pixels)):
        raise RouteError('Measure the live Factorio display scale and template zoom')
    camera = options.get('camera_center')
    if camera and not viewport.contains(*camera):
        raise RouteError('The calibrated template camera is outside the live playfield')
    view = calibrated_fixture(case, manifest, list(playfield), scale,
                              camera_center=camera, pixels_per_tile=pixels)
    for field in ('sidebar_region', 'title_regions', 'world_title', 'lamp_region', 'discard_lamp_region', 'underlay_region', 'card_point',
                  'map_change_minimum', 'underlay_change_minimum', 'library_scoped_ocr', 'library_card_glyphs',
                  'library_label_glyphs', 'verify_commit_reopen'):
        if field in options:
            view[field] = options[field]

    action = case['action']
    required_region = ('lamp_region' if action in {'commit', 'discard', 'review-draft', 'version-list'}
                       else 'underlay_region' if action == 'underlay' else None)
    if required_region:
        region = LibraryRoute(desktop, case, view, vision).read_map_region(required_region)
        if viewport.clip(region) != region or min(region.width, region.height) <= 0:
            raise RouteError(f'{required_region} does not fit the live library playfield')
        if ((action == 'discard' and len(view.get('published_versions', [])) == 1)
            or (action == 'commit' and view.get('verify_commit_reopen'))):
            alternate = LibraryRoute(desktop, case, view, vision).read_map_region('discard_lamp_region')
            overlap = alternate.clip(region)
            if viewport.clip(alternate) != alternate or min(alternate.width,alternate.height) <= 0:
                raise RouteError('The second Lamp tile does not fit the live library playfield')
            if overlap.width > 0 and overlap.height > 0:
                raise RouteError('The two Lamp regions need to identify different tiles')
    route = library_route(desktop, case, view, vision)
    if route.title(frame, 'Collection') or route.title(frame, 'Edit Template'):
        raise RouteError('Library checkpoint loaded with a Collection or template editor already open')
    route.focus_control(frame, 'View Template Library', route.sidebar(frame))
    return view
