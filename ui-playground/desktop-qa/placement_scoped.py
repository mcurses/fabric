"""Read calibrated placement controls in original 1920x1080 desktop captures."""
from hashlib import sha256

from library_routes import Box, Label, normalized
from scoped_text import control, exact, native_pixels, read_lines


# Robot placement uses anchored panels near the minimap. Instant uses native
# centered dialogs. The individual boxes exclude surrounding labels.
DIALOGS = {
    'robots': {
        'Add a Template': (1620, 452, 1730, 474),
        'Patches': (1614, 733, 1670, 755),
        'Edit placement': (1647, 557, 1756, 579),
        'Click to select': (1719, 498, 1793, 518),
        'Select Template': (1638, 117, 1751, 139),
        'Search': (1638, 155, 1690, 177),
        'Position': (843, 450, 907, 472),
        'Custom': (927, 501, 993, 521),
        'Custom position': (1725, 547, 1789, 567),
        '90° option': (1670, 616, 1694, 629),
        '90° selected': (1669, 572, 1694, 586),
        '0° selected': (1669, 572, 1694, 586),
        'Cell origin': (1720, 546, 1793, 568),
        'Add Template': (1723, 591, 1789, 607),
        'Place freely': (1718, 639, 1799, 662),
    },
    'instant': {
        'Add a Template': (822, 405, 921, 430),
        'Click to select': (918, 447, 992, 470),
        'Select Template': (829, 278, 966, 301),
        'Search': (829, 318, 879, 337),
        'Cell origin': (913, 496, 995, 520),
        'Add Template': (913, 535, 994, 559),
    },
}

# Filtered cards are left-aligned beneath their category row. The same saved
# template can appear twice, once in Most common and once in its own category.
CARDS = {
    'robots': ((1642, 239, 1840), (1642, 291, 1840)),
    'instant': ((836, 401, 1040), (836, 452, 1040)),
}
SELECTED = {'robots': (1640, 508, 1880), 'instant': (846, 461, 1060)}


def label(item, expected=None):
    if item is None:
        return None
    x, y = item['x'], item['y']
    return Label(expected or item['text'], Box(x, y, x+item['width'], y+item['height']))


def active_button(frame, x, y):
    rgb = native_pixels(frame.path, (x-6, y-2, x+6, y+3))
    pixels = zip(rgb[0::3], rgb[1::3], rgb[2::3])
    return sum(min(r, g, b) >= 88 or (r >= 160 and 92 <= g <= 214 and b <= 100)
               for r, g, b in pixels) >= 47


def dialog(frame, mode, text, enabled=False):
    box = DIALOGS[mode].get(text)
    literals = {'Custom position': 'Custom', '90° option': '90°', '90° selected': '90°', '0° selected': '0°'}
    expected = literals.get(text, text)
    if text in {'0° selected', '90° selected', '90° option'} and box:
        if not exact(frame.path, 'Rotation', (1621, 574, 1664, 590), scale=3.5, color=True):
            return None
        item = label(exact(frame.path, expected, box, scale=4, color=True)
                     or exact(frame.path, expected, box, scale=6, segmentation=10, color=True))
    else:
        item = label(exact(frame.path, expected, box)) if box else None
    if item and enabled and not active_button(frame, box[0]-20, item.box.center[1]):
        return None
    return item


def sidebar_add(frame):
    for region in ((1619, 853, 1702, 874), (1617, 827, 1740, 849)):
        found = exact(frame.path, '+ Add a Template', region, compact=True)
        if found:
            return label(found, '+ Add a Template')
    return None


def editor(frame):
    return label(control(frame.path, 'editor-heading'))


def editor_status(frame):
    return label(control(frame.path, 'instance-status'))


def caption(frame, name, geometry, glyph=None):
    left, y, right = geometry
    width = right-left
    rows = 14
    rgb = native_pixels(frame.path, (left, y-7, right, y+7))
    pixels = list(zip(rgb[0::3], rgb[1::3], rgb[2::3]))
    if len(pixels) != width*rows or not active_button(frame, right-10, y):
        return None
    columns = []
    for column in range(width):
        opaque = sum(max(abs(a-b) for a, b in zip(pixels[i+column], pixels[i])) > 38
                     for i in range(0, len(pixels), width))
        if opaque < 2:
            continue
        if columns and columns[-1][1] == column-1:
            columns[-1][1] = column
        else:
            columns.append([column, column])
    if len(columns) < 2:
        return None
    icon, next_ink = columns[0], columns[1][0]
    # A separate native icon precedes the actual caption. Ensure the icon and
    # its gap are visible before cropping away any pixels to the left of text.
    if not (8 <= icon[1]-icon[0]+1 <= 17 and 3 <= next_ink-icon[1]-1 <= 9):
        return None
    region = (left+icon[1]+2, y-9, right, y+10)
    result = exact(frame.path, name, region, scale=4)
    if result is None:
        # End beyond the final visible ink column. Different padding can help
        # with a short suffix such as the 2 in Depot2.
        tight_right = min(right, left+columns[-1][1]+16)
        result = exact(frame.path, name, (region[0], region[1], tight_right, region[3]))
    if result is None and glyph:
        rgb = native_pixels(frame.path, (region[0], y-7, right, y+7))
        dark = bytes(max(pixel) < 75 for pixel in zip(rgb[0::3], rgb[1::3], rgb[2::3]))
        if sha256(dark).hexdigest() == glyph:
            left_ink = left+next_ink
            return Label(name, Box(left_ink, y-7, left+columns[-1][1]+1, y+7))
    return label(result)


def candidate(frame, mode, name, glyph=None):
    if not (dialog(frame, mode, 'Select Template') and dialog(frame, mode, 'Search')):
        return None
    for geometry in CARDS[mode]:
        item = caption(frame, name, geometry, glyph)
        if item:
            return item
    return None


def chosen(frame, mode, name, glyph=None):
    return caption(frame, name, SELECTED[mode], glyph)


def inspector_title(frame, titles, inspector):
    expected = {normalized(text) for text in titles}
    for native_header, scale in ((Box(1721,484,1908,505), 2.5), (Box(1731,430,1880,446), 4)):
        region = native_header.clip(inspector)
        if region.width < 80 or region.height < 12:
            continue
        rows = read_lines(frame.path, (region.left, region.top, region.right, region.bottom), scale)
        # In Map editor, a placed train stop's saved name follows its native title.
        def matching(row):
            text = normalized(row['text'])
            return text in expected or ('train stop' in expected and text.startswith('train stop '))
        matches = [row for row in rows if matching(row)]
        if len(matches) == 1:
            return label(matches[0])
    if 'train stop' in expected and inspector.contains(1731,430) and inspector.contains(1779,445):
        # The named stop's icon and user label are outside this caption-only crop.
        return label(exact(frame.path, 'Train stop', (1731,430,1780,446), scale=4))
    return None


def draft_row(frame):
    return label(exact(frame.path, 'New template (Draft)', (1639, 823, 1771, 844)))


def empty_composition(frame):
    if not (editor(frame) and control(frame.path, 'origin-row')):
        return False
    add = sidebar_add(frame)
    if not add:
        return False
    if add.box.center[1] < 850:
        return True
    return bool(exact(frame.path, 'Apply order', (1733, 824, 1809, 846)))



CLOSE_CONTROLS = {
    'Add a Template': ((1878, 466), (1880, 459, 1890, 472), (1810, 489, 1846, 505)),
    'Patches': ((1897, 746), (1891, 739, 1905, 758), (1830, 770, 1862, 784)),
    'Edit Instance': ((1898, 751), (1891, 741, 1905, 761), (1828, 771, 1869, 796)),
    'Edit placement': ((1878, 568), (1859, 560, 1880, 574), (1809, 583, 1856, 608)),
}


def close_hover(frame, title, offset=0):
    heading = editor(frame) if title == 'Edit Instance' else dialog(frame, 'robots', title)
    if not heading:
        return False
    _, icon, tooltip = CLOSE_CONTROLS[title]
    rgb = native_pixels(frame.path, icon)
    amber = sum(r > 190 and 100 < g < 205 and b < 100 for r, g, b in zip(rgb[0::3], rgb[1::3], rgb[2::3]))
    left, top, right, bottom = tooltip
    shifted = (left+offset, top, right+offset, bottom)
    if amber < 20:
        return False
    if exact(frame.path, 'Close', shifted):
        return True
    return bool(exact(frame.path, 'Close', (left+offset-5, top-2, right+offset+5, bottom+3), segmentation=11))


def sidebar_row(frame, name):
    for top, bottom in ((788, 815), (823, 845), (894, 934)):
        item = exact(frame.path, name, (1639, top, 1830, bottom), scale=4)
        if item is None:
            # An isolated amber status dot follows some committed rows. Ignore
            # it only when no bright caption text follows the observed dot.
            left, right = 1650, 1830
            rgb = native_pixels(frame.path, (left, top, right, bottom))
            pixels = list(zip(rgb[0::3], rgb[1::3], rgb[2::3]))
            dots = [(i % (right-left), i // (right-left)) for i, (r,g,b) in enumerate(pixels)
                    if r >= 146 and 80 <= g <= 200 and b < 85]
            if 4 <= len(dots) <= 10:
                x0, x1 = min(x for x,y in dots), max(x for x,y in dots)
                if x1-x0 <= 3 and not any(min(pixel) >= 160 and i % (right-left) > x1
                                         for i, pixel in enumerate(pixels)):
                    item = exact(frame.path, name, (1639, top, left+x0-1, bottom), scale=4)
        if item:
            return label(item)
    return None


def apply_order(frame):
    rows = ((824, 846), (852, 876), (884, 907), (933, 959))
    return any(exact(frame.path, 'Apply order', (1733, top, 1809, bottom)) for top, bottom in rows)


def placement_button(frame):
    if not dialog(frame, 'robots', 'Patches'):
        return None
    left, top, right = 1650, 762, 1870
    rgb = native_pixels(frame.path, (left, top, right, top+1))
    ranges = []
    for x, pixel in enumerate(zip(rgb[0::3], rgb[1::3], rgb[2::3]), left):
        if min(pixel) > 90:
            if ranges and ranges[-1][1] == x-1:
                ranges[-1][1] = x
            else:
                ranges.append([x, x])
    buttons = [(x0,x1) for x0,x1 in ranges if 75 <= x1-x0 <= 90]
    if len(buttons) != 1:
        return None
    x0, x1 = buttons[0]
    return label(exact(frame.path, 'Placement', (x0+3, 763, x1-2, 780)))


def offset_caption(frame, name):
    fields = {'Horizontal offset': (1649, 583, 1728, 602),
              'Vertical offset': (1651, 608, 1722, 621)}
    return label(exact(frame.path, name, fields[name], scale=4))



def map_editor(frame):
    return label(exact(frame.path, 'Map editor', (8,58,186,175), segmentation=11))


def edit_on_map(frame):
    return label(exact(frame.path, 'Edit on Map', (68,770,145,788)))
