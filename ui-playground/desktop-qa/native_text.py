"""Read calibrated Factorio inspector and tooltip captions from native PNGs."""

import re

from scoped_text import native_pixels, read_lines


_QUALITY = re.compile(r'\s+\((?:uncommon|rare|epic|legendary)\)\s*$', re.IGNORECASE)
_NAMED_ENTITIES = {'roboport', 'train stop'}


def words(text):
    return re.findall(r'[a-z0-9]+', text.casefold())


def caption_matches(actual, expected, inspector=False):
    if inspector:
        actual = _QUALITY.sub('', actual)
    observed, wanted = words(actual), words(expected)
    if not wanted:
        return False
    # Tiny Factory UI type can lose a space without losing the letters.
    if ''.join(observed) == ''.join(wanted):
        return True
    # These two inspectors display the assigned entity name beside the prototype.
    return inspector and ' '.join(wanted) in _NAMED_ENTITIES and observed[:len(wanted)] == wanted


def read_caption(path, region, expected, *, inspector=False, scale=3):
    rows = read_lines(path, region, scale=scale, segmentation=7)
    matches = [row for row in rows if caption_matches(row['text'], expected, inspector)]
    return matches[0] if len(matches) == 1 else None


def recovery_slot_empty(path, point):
    x, y = point
    # A hovered empty slot has a flat yellow center, unlike an item sprite.
    pixels = native_pixels(path, (x-4, y-5, x+5, y+5))
    return pixels == bytes((255, 175, 0)) * 90


def recovery_caption(path, point, expected):
    x, y = point
    # Locate the continuous light tooltip header beside this exact slot.
    left, top, right = x+18, y+22, min(x+430, 1920)
    if not (0 <= left < right and 0 <= top < 1064):
        return None
    pixels = native_pixels(path, (left, top, right, top+3))
    width = right-left
    columns = []
    for column in range(width):
        shaded = []
        for row in range(3):
            index = (row*width+column)*3
            r, g, b = pixels[index:index+3]
            shaded.append(r >= 175 and g >= 151 and b >= 109 and
                          5 <= r-g <= 35 and 6 <= g-b <= 48)
        columns.append(all(shaded))

    start = next((index for index, shaded in enumerate(columns) if shaded), width)
    if not 1 <= start <= 20:
        return None
    end = next((index for index in range(start, width) if not columns[index]), width)
    if end-start < 45 or end == width:
        return None
    header = (left+start, top+1, left+end, top+16)
    return read_caption(path, header, expected) or read_caption(path, header, expected, scale=3.5)


def has_indicator(path, region, expected):
    needle = ' ' + ' '.join(words(expected)) + ' '
    return any(needle in ' ' + ' '.join(words(row['text'])) + ' '
               for row in read_lines(path, region, scale=2.5, segmentation=11))
