"""Read the fixed Bay controls in original 1920×1080 Mini screenshots."""

from functools import lru_cache
import re

from library_routes import Box, Label, RouteError
from placement_routes import PlacementRoute
from scoped_text import native_pixels, read_lines


TITLES = {
    'Edit Instance': (622, 504, 715, 522),
    'Select Template': (1637, 115, 1765, 138),
    'Remove Template?': (870, 452, 1008, 476),
}
SLOT_NAMES = ('Empty', 'Bayspine Requester', 'Bayspine Provider')


def key(text):
    return re.sub(r'[^a-z0-9]', '', text.casefold())


@lru_cache(maxsize=320)
def lines(path, bounds, segmentation=7, scale=3.5, color=True):
    return tuple(Label(row['text'], Box(row['x'], row['y'],
                                       row['x'] + row['width'], row['y'] + row['height']))
                 for row in read_lines(path, bounds, scale, segmentation, color)
                 if row['width'] and row['height'])


def read_control(frame, bounds, names, segmentation=7, scale=3.5):
    allowed = {key(name): name for name in names}
    matches = [Label(allowed[key(label.text)], label.box)
               for label in lines(frame.path, bounds, segmentation, scale)
               if key(label.text) in allowed]
    return matches[0] if len(matches) == 1 else None


def fallback_enabled(view):
    return view.get('bay_scoped_ocr', False)


class BayPanels:
    def title(self, frame, title, focused_region=None):
        if not fallback_enabled(self.fixture) or title not in TITLES:
            return super().title(frame, title)
        return read_control(frame, TITLES[title], (title,))

    def label(self, frame, text, region=None, partial=False, block=False):
        if fallback_enabled(self.fixture):
            sites = {
                'Edit instance': (1745, 379, 1908, 410),
                'Bay spine': (651, 587, 706, 606),
                'The Grid': (651, 552, 700, 573),
                'Remove Template?': TITLES['Remove Template?'],
                'Remove': (969, 500, 1029, 519),
                'Cancel': (886, 500, 946, 519),
                'Position': (1617, 524, 1730, 545),
                'Add a Template': (1624, 455, 1733, 475),
            }
            if text in sites:
                return read_control(frame, sites[text], (text,))
        return super().label(frame, text, region, partial, block)

    def hover_tooltip(self, position, text, offsets=(0,)):
        if not fallback_enabled(self.fixture) or text not in {'Close', 'Empty this slot'}:
            return super().hover_tooltip(position, text, offsets)
        for offset in offsets:
            dx, dy = offset if isinstance(offset, tuple) else (offset, 0)
            x, y = (position[0] + round(dx*self.scale), position[1] + round(dy*self.scale))
            self.pointer('move', (x, y))
            self.sleep(.75)
            frame = self.frame()
            if text == 'Empty this slot':
                crops = ((18, 22, 97, 41), (19, 25, 88, 38), (-100, 22, -19, 43))
            else:
                crops = ((20, 22, 61, 38), (-78, 17, -24, 47), (12, 17, 78, 47))
            for left, top, right, bottom in crops:
                box = Box(x+left, y+top, x+right, y+bottom).clip(frame.bounds)
                if box.width > 28 and read_control(
                        frame, (box.left, box.top, box.right, box.bottom), (text,), scale=4):
                    return (x, y), frame
        return super().hover_tooltip(position, text, offsets)

    def bay_slot_labels(self, frame):
        offsets = ((0, 0), (12, 120))
        for index in range(3):
            name = f'Slot {index+1}'
            header = None
            for x, delta in offsets:
                y = delta + index * 24
                header = read_control(frame, (644+x, 616+y, 675+x, 635+y), (name,))
                if header:
                    break
            if not header:
                continue
            yield header
            value = read_control(frame, (726+x, 616+y, 879+x, 636+y), SLOT_NAMES[1:])
            if not value:
                value = read_control(frame, (708+x, 616+y, 761+x, 636+y), (SLOT_NAMES[0],))
            if value:
                yield value

    def bay_picker_rows(self, frame):
        # The text is left-aligned after the item icon. Locate the real row
        # backgrounds first so duplicate categories or vanilla tips can shift.
        x, first, last = 1826, 218, 407
        rgb = native_pixels(frame.path, (x, first, x+4, last))
        visible = []
        for i in range(last-first):
            line = rgb[i*12:i*12+12]
            visible.append(sum(min(r, g, b) >= 104 or (r > 150 and g > 80 and b < 100)
                               for r, g, b in zip(line[0::3], line[1::3], line[2::3])) >= 3)
        start = None
        for i, button in enumerate((*visible, False)):
            if button and start is None:
                start = i
            elif not button and start is not None:
                if 10 <= i-start <= 23:
                    y = first + (start+i)//2
                    label = read_control(frame, (1666, y-8, 1813, y+8), SLOT_NAMES[1:])
                    if label:
                        yield label
                start = None

    def confirm_bay_prompt(self, frame):
        return read_control(frame, (876, 478, 1047, 494),
                            ('Remove Bay spine from this instance?',))


class BayRemovalRoute(BayPanels, PlacementRoute):
    pass
