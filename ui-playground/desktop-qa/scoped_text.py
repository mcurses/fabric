#!/usr/bin/env python3
"""Read exact Factorio controls from archived or newly captured 1920×1080 PNGs."""
import argparse
import csv
import hashlib
import io
import json
from pathlib import Path
import struct
import subprocess


# Each crop is inside the relevant control or its dedicated label lane.
# Coordinates were measured from native Mini captures.
ROLES = {
    'menu-load': ((904, 505, 1019, 532), 'Load game', 2.5, 7, False),
    'menu-load-editor': ((904, 485, 1019, 508), 'Load game', 2.5, 7, False),
    'save-alias': ((446, 334, 508, 351), 'qa-fabric', 4.0, 7, True),
    'activate-load': ((1427, 742, 1476, 765), 'Load', 2.5, 11, False),
    'library-status': ((24, 684, 185, 720), 'View Template Library', 2.5, 7, False),
    'instance-status': ((1745, 379, 1908, 410), 'Edit instance', 2.5, 7, False),
    'editor-heading': ((1614, 743, 1696, 762), 'Edit Instance', 2.5, 7, False),
    'origin-row': ((1640, 792, 1775, 817), 'Placement QA origin', 2.5, 7, False),
    'remove-dialog': ((790, 450, 1040, 470), 'Remove Template?', 2.5, 11, False),
    'confirm-remove': ((960, 499, 1041, 523), 'Remove', 2.5, 7, False),
    'cancel-remove': ((880, 499, 953, 524), 'Cancel', 2.5, 7, False),
    'next-add-button': ((1617, 827, 1740, 849), '+ Add a Template', 2.5, 7, False),
    'next-add-dialog': ((821, 405, 918, 433), 'Add a Template', 2.5, 7, False),
    'next-add-picker': ((908, 451, 1005, 470), 'Click to select', 2.5, 7, False),
}


def read_lines(path, box, scale=2.5, segmentation=7, preserve_color=False):
    x, y, right, bottom = box
    if not (0 <= x < right <= 1920 and 0 <= y < bottom <= 1080):
        raise ValueError('Control crop is outside the native screenshot')
    with Path(path).open('rb') as image:
        header = image.read(24)
    if len(header) != 24 or header[:8] != b'\x89PNG\r\n\x1a\n' or struct.unpack('>II', header[16:24]) != (1920, 1080):
        raise ValueError('Expected an original 1920×1080 Mini PNG')
    transformation = [
        'magick', str(path), '-crop', f'{right-x}x{bottom-y}+{x}+{y}', '+repage',
    ]
    if not preserve_color:
        transformation.extend(('-colorspace','Gray'))
    transformation.extend(('-filter','Lanczos','-resize',f'{scale*100:.0f}%','png:-'))
    data = subprocess.check_output(transformation, timeout=5)
    content = subprocess.check_output(
        ['tesseract', 'stdin', 'stdout', '--psm', str(segmentation), '-l', 'eng', 'tsv'],
        input=data, timeout=5, stderr=subprocess.DEVNULL,
    )
    lines = {}
    for word in csv.DictReader(io.StringIO(content.decode('utf8')), delimiter='\t'):
        if word['level'] != '5' or not word['text'].strip():
            continue
        group = tuple(word[id] for id in ('block_num','par_num','line_num'))
        lines.setdefault(group, []).append(word)
    rows = []
    for words in lines.values():
        left = min(int(w['left']) for w in words)
        top = min(int(w['top']) for w in words)
        width = max(int(w['left'])+int(w['width']) for w in words)-left
        height = max(int(w['top'])+int(w['height']) for w in words)-top
        rows.append(dict(text=' '.join(w['text'] for w in words),
                         confidence=min(float(w['conf']) for w in words)/100,
                         x=round(x+left/scale), y=round(y+top/scale),
                         width=round(width/scale), height=round(height/scale)))
    return rows


def exact(path, expected, box, scale=2.5, segmentation=7, color=False, compact=False):
    def key(value):
        words = value.casefold().split()
        return ('' if compact else ' ').join(words)

    matches = [row for row in read_lines(path, box, scale, segmentation, color)
               if key(row['text']) == key(expected)]
    return matches[0] if len(matches) == 1 else None


def control(path, role):
    box, expected, scale, segmentation, color = ROLES[role]
    # At this size Tesseract can join "Add a". The actual plus and letters are required.
    return exact(path, expected, box, scale, segmentation, color, role == 'next-add-button')


def native_pixels(path, box):
    x, y, right, bottom = box
    return subprocess.check_output(
        ['magick', str(path), '-crop', f'{right-x}x{bottom-y}+{x}+{y}', '+repage',
         '-depth', '8', 'rgb:-'], timeout=5,
    )


def glyph_signature(path, box):
    rgb = native_pixels(path, box)
    foreground = bytes(min(pixel) >= 130 for pixel in zip(rgb[0::3], rgb[1::3], rgb[2::3]))
    return hashlib.sha256(foreground).hexdigest()


def point(label):
    return (label['x']+label['width']//2, label['y']+label['height']//2)


def removal_row(path, name, glyphs):
    box = glyphs.get('row_region', (1639, 824, 1825, 844))
    row = exact(path, name, box)
    expected_glyph = glyphs.get('row')
    if row is None and expected_glyph and expected_glyph == glyph_signature(path, box):
        # This calibrated single-row crop contains the archived exact label glyphs.
        row = dict(x=1645, y=829, width=1, height=8)
    return row


def remove_icon(path, row, editor, first_row=False, minimum_amber=60):
    # The editor closes at the screen edge. The cross is a separate rightmost cell.
    x, y = 1904, point(row)[1]
    expected_row = 798 <= y <= 803 if first_row else 830 <= y <= 834
    if not 1617 <= editor['x'] <= 1619 or not expected_row:
        return None
    box = (x-5, y-5, x+6, y+6)
    rgb = native_pixels(path, box)
    pixels = list(zip(rgb[0::3], rgb[1::3], rgb[2::3]))
    # A genuine hover lights the button amber and leaves the dark cross centered.
    amber = sum(r > 190 and 100 < g < 205 and b < 100 for r, g, b in pixels)
    dark = sum(max(color) < 100 for color in pixels[46:75])
    return (x,y) if amber >= minimum_amber and 2 <= dark <= 25 else None


def removal_prompt(path, title, name, glyphs, cancel=False):
    # The modal width depends on the visible question. The flat title-aligned body
    # at y=477 identifies its right border before recognition of its text.
    left = title['x']-1
    rgb = native_pixels(path, (left,477,1170,478))
    background = bytes((45,44,45))
    right = next((x for x in range(125,1170-left)
                  if rgb[3*x:3*x+3] != background), None)
    if right is None:
        return None
    box = (left,478,left+right,493)
    question = exact(path, f'Remove {name} from this instance?', box, scale=4)
    if question is None:
        expected_glyph = glyphs.get('question')
        if not expected_glyph or expected_glyph != glyph_signature(path, box):
            return None
    # The two equal-width native buttons start immediately under the question.
    if cancel:
        return exact(path, 'Cancel', (left,499,left+81,521), segmentation=11)
    return exact(path, 'Remove', (left+84,499,left+165,521), segmentation=11)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('screenshot', type=Path)
    parser.add_argument('--role', required=True, choices=ROLES)
    options = parser.parse_args()
    label = control(options.screenshot, options.role)
    print(json.dumps(label))
    raise SystemExit(0 if label is not None else 1)
