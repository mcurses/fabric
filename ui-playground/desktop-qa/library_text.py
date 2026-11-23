"""Read the small, calibrated Collection controls without Apple Vision."""

from dataclasses import dataclass
import hashlib
from itertools import groupby

from library_routes import Box, Label, LibraryRoute, RouteError, Vision, normalized
from scoped_text import read_lines


TITLE_LANES = {
    'Collection': ((741, 311, 810, 329),),
    'Edit Template': ((616, 504, 729, 526), (1180, 504, 1297, 526), (1228, 504, 1325, 526),
                      (242, 504, 1738, 528)),
    'Edit Instance': ((627, 505, 709, 526), (601, 498, 736, 529), (1120, 480, 1305, 536),
                      (1613, 740, 1725, 770)),
    'Template Changes': ((1517, 500, 1671, 521), (1543, 500, 1697, 521),
                         (1564, 502, 1686, 522), (240, 499, 1916, 526)),
    'Edit Metadata': ((817, 361, 947, 384),),
}

SIDEBAR_CONTROLS = {
    'View Template Library': (24, 684, 185, 720),
    'Edit on Map': (24, 760, 185, 795),
}
INSPECTOR_HEADING = Box(1729, 422, 1918, 451)
METADATA_NAME_FIELD = Box(831, 402, 1083, 425)
CONTROL_LANES = {
    'World': ((211, 94, 285, 115), (7, 62, 85, 85)),
    'Map editor': ((5, 94, 120, 117),),
    'Items': ((952, 208, 1006, 239),),
    'Lamp': ((1156, 216, 1198, 231), (1015, 344, 1055, 360),
             (1729, 422, 1918, 451)),
}
REVIEW_CONTROLS = {
    'Added': ((8, 51, 77, 70),),
    'No changes': ((8, 40, 104, 60),),
    'Stitch into Template': ((118, 80, 245, 101), (118, 66, 245, 84)),
    'Discard Changes': ((127, 110, 235, 132), (127, 97, 235, 115)),
}
REVIEW_VERSION = ((8, 120, 72, 142), (8, 133, 72, 155),
                  (8, 120, 95, 141), (8, 133, 95, 154))


def crop_sequence(frame, region, scale=3, segmentation=7):
    crop = region.clip(frame.bounds)
    return read_lines(frame.path, (crop.left, crop.top, crop.right, crop.bottom), scale, segmentation)


def label(row):
    return Label(row['text'], Box(row['x'], row['y'], row['x']+row['width'], row['y']+row['height']))


def compact(text):
    return normalized(text).replace(' ', '')


def unique_line(frame, region, expected):
    segmentation = 7 if region.width <= 245 and region.height <= 55 else 11
    matches = [label(row) for row in crop_sequence(frame, region, segmentation=segmentation)
               if compact(row['text']) == compact(expected)]
    return matches[0] if len(matches) == 1 else None


@dataclass(frozen=True)
class CardSlot:
    point: tuple
    icon_top: int
    caption: Box
    glyph_box: Box
    digest: str


def bright_glyphs(pixels, outer, region):
    """Read only the bright foreground pixels within the verified label bounds."""
    positions = []
    for y in range(region.top, region.bottom):
        offset = ((y - outer.top) * outer.width - outer.left) * 3
        for x in range(region.left, region.right):
            i = offset + x * 3
            r, g, b = pixels[i:i+3]
            if min(r, g, b) >= 143 and max(r, g, b) - min(r, g, b) <= 28:
                positions.append((x, y))
    if not positions:
        return None, None
    x0 = min(p[0] for p in positions)
    y0 = min(p[1] for p in positions)
    box = Box(x0, y0, max(p[0] for p in positions)+1, max(p[1] for p in positions)+1)
    mask = bytearray(box.width*box.height)
    for x, y in positions:
        mask[(y-y0)*box.width+x-x0] = 1
    return box, bytes(mask)


def glyph_reference(frame, region, vision):
    box, mask = bright_glyphs(vision.pixels(frame,region),region,region)
    if not box:
        raise RouteError('The reference crop contains no rendered text')
    return {'width':box.width,'height':box.height,'mask':mask.hex()}


def tooltip_lane(frame, position, vision):
    x,y=position
    border=Box(x+23,y+20,x+224,y+21).clip(frame.bounds)
    if border.left!=x+23 or border.top!=y+20 or border.width<32:
        return None
    pixels=vision.pixels(frame,border)
    for offset,(r,g,b) in enumerate(zip(pixels[0::3],pixels[1::3],pixels[2::3])):
        if not (73<=r<=124 and r-g>=6 and g-b>=6):
            if offset>=28:
                return Box(x+24,y+23,border.left+offset-2,y+40).clip(frame.bounds)
            return None
    return None


def left_close_tooltip_lane(frame, position, vision):
    x, y = position
    border = Box(x-83,y+20,x-15,y+21).clip(frame.bounds)
    if border.width != 68 or border.height != 1:
        return None
    pixels = vision.pixels(frame,border)
    light = (73 <= r <= 124 and r-g >= 6 and g-b >= 6
             for r,g,b in zip(pixels[0::3],pixels[1::3],pixels[2::3]))
    left = border.left
    for active, group in groupby(light):
        width = sum(1 for _ in group)
        if active and 28 <= width <= 60 and abs(left+width-(x-20)) <= 2:
            return Box(left+1,y+23,left+32,y+40).clip(frame.bounds)
        left += width
    return None


def subject_lane(frame, panel):
    return Box(panel.left+6,panel.top+24,panel.left+215,panel.top+45).clip(frame.bounds)


def card_slots(frame, panel, vision, scale):
    if scale != .75 or (frame.bounds.width, frame.bounds.height) != (1920, 1080):
        raise RouteError('Collection row fallback requires its measured 1920×1080 layout at 75% UI scale')
    body = Box(panel.left+4, panel.top+36, min(panel.right, panel.left+435), panel.top+350).clip(frame.bounds)
    pixels = vision.pixels(frame, body)
    for x in (panel.left + 54 + 81 * column for column in range(5)):
        center = x - body.left
        dark = []
        for y in range(body.height):
            indices = range((y*body.width+center-24)*3, (y*body.width+center+25)*3, 3)
            dark.append(sum(max(pixels[index:index+3]) < 45 for index in indices) >= 45)
        row = 0
        while row + 58 < len(dark):
            # The two full-width dark edges identify one complete, uncut icon.
            if dark[row] and (row==0 or not dark[row-1]) and sum(dark[row:row+6])>=4 and sum(dark[row+51:row+56])>=2:
                top = body.top + row
                caption = Box(x-39,top+61,x+40,min(top+107,body.bottom))
                if caption.height >= 28:
                    glyph_box, mask = bright_glyphs(pixels, body, caption)
                    if glyph_box:
                        size=f'{glyph_box.width}x{glyph_box.height}:'.encode()
                        digest=hashlib.sha256(size+mask).hexdigest()
                        yield CardSlot((x, top+28), top, caption, glyph_box, digest)
                row += 56
            else:
                row += 1


class ScopedLibraryVision(Vision):
    def focused_labels(self, frame, region):
        if region==INSPECTOR_HEADING:
            return [label(row) for row in crop_sequence(frame,region)]
        return super().focused_labels(frame,region)


class ScopedLibraryRoute(LibraryRoute):
    def __init__(self, desktop, case, fixture, vision=None, **options):
        # General controls may still use the bounded Tesseract regions in Vision.
        super().__init__(desktop, case, fixture, ScopedLibraryVision(), **options)
        self.cards_by_caption = {}

    def inspector(self, frame):
        if INSPECTOR_HEADING.clip(frame.bounds)!=INSPECTOR_HEADING:
            raise RouteError('The native inspector is outside the calibrated library frame')
        return INSPECTOR_HEADING

    def title(self, frame, title, focused_region=None):
        lanes = TITLE_LANES.get(title, ())
        if focused_region:
            focus = Box(*focused_region)
            scopes = tuple(values for values in lanes if Box(*values).clip(focus)==Box(*values))
            scopes += (focused_region,)
        else:
            known = self.fixture.get('title_regions', {}).get(title)
            scopes = (known,) if known else lanes
        alternate=None
        for values in scopes:
            match = unique_line(frame, Box(*values), title)
            if match and match.text.casefold().strip()==title.casefold():
                return match
            if match and alternate is None:
                alternate=match
        if alternate:
            return alternate
        if scopes and title in {'Collection', 'Edit Template', 'Edit Instance'}:
            return None
        return super().title(frame, title, focused_region)

    def focus_control(self, frame, text, region):
        if text in {self.name,self.name+' [QA]'} and METADATA_NAME_FIELD.clip(region)==METADATA_NAME_FIELD:
            match=unique_line(frame,METADATA_NAME_FIELD,text)
            if match:
                return match
        category=self.case['setup'].get('category')
        if category and text==f'{self.name} {category}':
            title=self.title(frame,'Edit Template')
            if title:
                scope=subject_lane(frame,self.panel(frame,'Edit Template',title))
                if scope.clip(region)==scope:
                    match=self.rendered_label(frame,scope,f'{self.name} ({category})')
                    if match:
                        return match
        known = SIDEBAR_CONTROLS.get(text)
        if known:
            scoped = Box(*known).clip(region)
            if min(scoped.width,scoped.height)>0:
                match = unique_line(frame, scoped, text)
                if match:
                    return match
        if region.width <= 340 and region.height <= 56:
            match = unique_line(frame, region, text)
            if match:
                return match
        return super().focus_control(frame,text,region)

    def label(self, frame, text, region=None, partial=False, block=False):
        if region is not None:
            for values in CONTROL_LANES.get(text, ()):
                lane=Box(*values)
                if lane.clip(region)==lane:
                    match=unique_line(frame,lane,text)
                    if match:
                        return match
            if text == 'View Changes' and 270 <= region.width <= 340 and 32 <= region.height <= 50:
                lane = Box(region.left+131,region.top+22,region.left+213,region.top+38)
                match = unique_line(frame,lane,text)
                if match:
                    return match
            if region.width > 220 and region.height > 140 and region.left > 300:
                controls = REVIEW_VERSION if text.startswith('Version ') else REVIEW_CONTROLS.get(text, ())
                for x0, y0, x1, y1 in controls:
                    lane = Box(region.left+x0, region.top+y0, region.left+x1, region.top+y1).clip(region)
                    if min(lane.width, lane.height) > 0:
                        match = unique_line(frame, lane, text)
                        if match:
                            return match
        return super().label(frame,text,region,partial,block)

    def version_option(self, frame, picker, dropdown, name):
        x, y = picker.box.center
        band = Box(x-62,y-13,x+82,y+4).clip(frame.bounds)
        pixels = self.vision.pixels(frame,band)
        for row in range(band.height):
            start = row*band.width*3
            rgb = pixels[start:start+band.width*3]
            gold = (r >= 180 and g >= 110 and 10 <= r-g <= 90 and 35 <= g-b <= 150
                    for r,g,b in zip(rgb[0::3],rgb[1::3],rgb[2::3]))
            left = band.left
            for active, group in groupby(gold):
                width = sum(1 for _ in group)
                if active and 77 <= width <= 94 and left <= x < left+width:
                    matches = []
                    for offset in (21,42):
                        top = band.top+row+offset
                        lane = Box(left,top,left+width-7,top+18).clip(frame.bounds)
                        match = unique_line(frame,lane,name)
                        if match:
                            matches.append(match)
                    return matches[0] if len(matches) == 1 else None
                left += width
        return None

    def sidebar(self, frame):
        scope = Box(16, 635, 200, 855)
        if not self.focus_control(frame, 'View Template Library', scope):
            raise RouteError('The Fabric library sidebar is not visible in its calibrated lane')
        return scope

    def matching_cards(self, frame, panel):
        slots = list(card_slots(frame, panel, self.vision, self.scale))
        dictionary = self.fixture.get('library_card_glyphs', {})
        fingerprints = dictionary.get(self.name, ())
        exact = [slot for slot in slots if slot.digest in fingerprints]
        if exact:
            return exact
        recognized = {digest for candidates in dictionary.values() for digest in candidates}
        matches = []
        for slot in slots:
            if slot.digest in recognized:
                continue
            rows = crop_sequence(frame, slot.caption, scale=4, segmentation=6)
            found = ' '.join(row['text'] for row in sorted(rows, key=lambda value:value['y']))
            if compact(found) == compact(self.name):
                matches.append(slot)
        return matches

    def card(self, allow_scroll=True, exact_only=False):
        for _ in range(10 if allow_scroll else 1):
            frame = self.frame()
            panel = self.panel(frame, 'Collection')
            slots = self.matching_cards(frame, panel)
            if len(slots)==1:
                slot = slots[0]
                self.cards_by_caption = {slot.glyph_box: slot}
                return frame, panel, slot.glyph_box
            if not allow_scroll or slots or not self.scroll_cards(frame, self.card_body(panel)):
                break
            self.pointer('move',(panel.left+12,panel.top+10))
            self.sleep(.15)
        raise RouteError(f'Cannot verify a unique rendered Collection card for {self.name!r}')

    def card_icon(self, caption):
        row = self.cards_by_caption.get(caption)
        if row is None:
            raise RouteError('The Collection icon needs its verified caption')
        return row.point

    def visible_card_icon(self):
        _, panel, caption = self.card(exact_only=True)
        return panel, self.card_icon(caption)

    def rendered_label(self, frame, scope, expected):
        reference=self.fixture.get('library_label_glyphs',{}).get(expected)
        if reference:
            box,mask=bright_glyphs(self.vision.pixels(frame,scope),scope,scope)
            if (box and box.width==reference['width'] and box.height==reference['height']
                and mask.hex()==reference['mask']):
                return Label(expected,box)
        return unique_line(frame,scope,expected)

    def require_template_subject(self, frame, panel):
        category=self.case['setup'].get('category')
        expected=f'{self.name} ({category})' if category else self.name
        match=self.rendered_label(frame,subject_lane(frame,panel),expected)
        if not match:
            raise RouteError(f'The exact Edit Template subject {expected!r} was not visible')
        return match

    def hover_tooltip(self, position, text, offsets=(0,)):
        card_tooltip = text == 'Edit '+self.name
        if not card_tooltip and text not in {'Close', 'Search'}:
            return super().hover_tooltip(position,text,offsets)
        for offset in offsets:
            dx,dy=offset if isinstance(offset,tuple) else (offset,0)
            x,y=position[0]+round(dx*self.scale),position[1]+round(dy*self.scale)
            self.pointer('move',(x,y))
            self.sleep(.65)
            frame=self.frame()
            if card_tooltip:
                lane = tooltip_lane(frame, (x,y), self.vision)
                match = lane and self.rendered_label(frame,lane,text)
            elif text == 'Close':
                lane = tooltip_lane(frame, (x,y), self.vision)
                if lane:
                    lane = Box(lane.left,lane.top,min(lane.right,lane.left+28),lane.bottom)
                match = lane and unique_line(frame,lane,text)
                if not match:
                    left = left_close_tooltip_lane(frame, (x,y), self.vision)
                    match = left and unique_line(frame,left,text)
            else:
                lane = Box(x+22,y+21,x+121,y+41).clip(frame.bounds)
                match = unique_line(frame,lane,'Search Command F')
            if match:
                return (x,y),frame
        if not card_tooltip:
            return super().hover_tooltip(position,text,offsets)
        raise RouteError(f'Cannot verify the exact tooltip {text!r} at its Collection icon')

    def category_witness(self, frame, panel, card):
        slot = self.cards_by_caption.get(card)
        if slot is None:
            raise RouteError('The category witness has no verified Collection row')
        category = self.case['setup']['category']
        count = self.fixture['category_counts'][category]
        lane = Box(panel.left+10,slot.icon_top-29,panel.left+157,slot.icon_top-3)
        if not unique_line(frame, lane, f'{category} {count}'):
            raise RouteError('The exact template card and its preceding category count are not both visible')
        return f'{self.name} is below {category} with {count} template cards.'
