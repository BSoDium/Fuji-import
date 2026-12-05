# Generates Fuji Cull's icon artwork: the Icon Composer layers (AppIcon.icon/Assets/*.svg), a flat SVG of the whole
# icon, PNG previews and the outlines make_icon.swift draws for the flat fallback.
# Needs Python 3 with shapely and Pillow:   python3 icon_art.py <out-folder>
# then copy <out>/Assets/*.svg and icon.json into AppIcon.icon/, and artwork.swift into make_icon.swift.
#
# The picture: a low sun behind a wide, dark Fuji, its jagged snowcap running down in streaks, the middle of the
# snow line dipping into a check mark. Full bleed: macOS cuts the shape and adds the glass, depth and shadows.
# The layers never overlap, so the order Icon Composer stacks them in doesn't change the picture.
import json, math, os, sys
from shapely.geometry import Polygon, Point, box
from PIL import Image, ImageDraw

SKY, SKY_DARK = '#F4E7CB', '#1B1A22'
LAYERS = {  # name: (light, dark)
    'sun': ('#EF5F56', '#D2504A'),
    'mountain': ('#201E26', '#3A3744'),
    'snow': ('#FFFFFF', '#ECEAF2'),
}

def flank(sign, n=60):
    x0 = 438 if sign < 0 else 586
    return [(x0 + sign * 520 * t, 418 + 360 * t ** 0.58) for t in (i / n for i in range(n + 1))]

def y_on(fl, x):
    for (x0, y0), (x1, y1) in zip(fl, fl[1:]):
        if min(x0, x1) <= x <= max(x0, x1):
            return y0 + (y1 - y0) * (x - x0) / (x1 - x0)

def shapes():
    left, right = flank(-1), flank(1)
    summit = [(586, 418), (562, 410), (540, 420), (512, 408), (486, 419), (462, 409), (438, 418)]
    mountain = Polygon(summit + left[1:] + [(-80, 1100), (1104, 1100)] + right[::-1][:-1])
    # Snow line, left to right. Ragged at both ends with a few long streaks; in the middle a short drop and a long
    # climb: the check mark.
    line = [(206, y_on(left, 206) - 3),
            (226, 650), (236, 668), (246, 694), (254, 672), (264, 652),        # short streak
            (288, 660), (300, 676), (308, 708), (314, 730), (320, 708), (330, 668), (346, 650),  # long streak
            (366, 638), (378, 626), (390, 640),           # a shoulder before the check
            (478, 708),                                   # the notch: short drop in, long climb out
            (544, 648), (552, 664), (560, 650), (640, 572),
            (662, 590), (672, 612), (680, 644), (688, 618), (700, 600),       # streak
            (724, 612), (738, 640), (748, 680), (756, 700), (764, 676), (772, 638), (792, 632),  # long streak
            (810, 660), (818, 688), (826, 664), (846, 652), (866, y_on(right, 866) - 3)]
    above = Polygon([(-200, line[0][1])] + line + [(1300, line[-1][1]), (1300, -200), (-200, -200)])
    snow = mountain.intersection(above)
    body = mountain.difference(snow)
    sun = Point(512, 452).buffer(318, resolution=128).difference(mountain).intersection(box(0, 0, 1024, 1024))
    return {'sun': sun, 'mountain': body.intersection(box(-80, 0, 1104, 1100)), 'snow': snow}

def rings(g):
    parts = list(g.geoms) if hasattr(g, 'geoms') else [g]
    return [p for p in parts if p.geom_type == 'Polygon' and not p.is_empty]

def path(g):
    def ring(c):
        return 'M' + ' L'.join(f'{x:.1f},{y:.1f}' for x, y in list(c)[:-1]) + ' Z'
    return ' '.join(ring(p.exterior.coords) + ''.join(' ' + ring(h.coords) for h in p.interiors) for p in rings(g))

HEAD = '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'

def write_svgs(out):
    os.makedirs(os.path.join(out, 'Assets'), exist_ok=True)
    s = shapes()
    for name, (light, _) in LAYERS.items():
        with open(os.path.join(out, 'Assets', name + '.svg'), 'w') as f:
            f.write(HEAD + f'  <path fill="{light}" fill-rule="evenodd" d="{path(s[name])}"/>\n</svg>\n')
    for dark in (False, True):
        body = f'  <rect width="1024" height="1024" fill="{SKY_DARK if dark else SKY}"/>\n'
        for name, cols in LAYERS.items():
            body += f'  <path fill="{cols[dark]}" fill-rule="evenodd" d="{path(s[name])}"/>\n'
        with open(os.path.join(out, 'fuji-cull-icon' + ('-dark' if dark else '') + '.svg'), 'w') as f:
            f.write(HEAD + body + '</svg>\n')
    return s

def p3(h):
    h = h.lstrip('#')
    return 'display-p3:' + ','.join(f'{int(h[i:i + 2], 16) / 255:.3f}' for i in (0, 2, 4)) + ',1.0'

def icon_json():
    def layer(name):
        return {'name': name, 'image-name': name + '.svg', 'glass': False,
                'fill-specializations': [{'appearance': 'dark', 'value': {'solid': p3(LAYERS[name][1])}}]}
    shadow = {'kind': 'neutral', 'opacity': 0.5}
    return {
        'color-space-for-untagged-svg-colors': 'display-p3',
        'fill': {'automatic-gradient': p3(SKY)},
        'fill-specializations': [{'appearance': 'dark', 'value': {'automatic-gradient': p3(SKY_DARK)}}],
        'groups': [
            {'name': 'Snow', 'specular': True, 'shadow': shadow, 'layers': [layer('snow')]},
            {'name': 'Mountain', 'specular': True, 'shadow': shadow, 'layers': [layer('mountain')]},
            {'name': 'Sun', 'specular': True, 'shadow': {'kind': 'layerColor', 'opacity': 0.4}, 'layers': [layer('sun')]},
        ],
        'supported-platforms': {'squares': {'platforms': ['macOS']}},
    }

def render(s, px, dark=False, tile=True, ss=4):
    S = 1024 * ss
    im = Image.new('RGBA', (S, S), SKY_DARK if dark else SKY)
    d = ImageDraw.Draw(im)
    for name, cols in LAYERS.items():
        for p in rings(s[name]):
            d.polygon([(x * ss, y * ss) for x, y in p.exterior.coords], fill=cols[dark])
    if tile:  # into the macOS tile: 824 grid, radius 185, as the system shows a full-bleed icon
        t = im.resize((824 * ss, 824 * ss), Image.LANCZOS)
        m = Image.new('L', t.size, 0)
        ImageDraw.Draw(m).rounded_rectangle((0, 0, t.size[0] - 1, t.size[1] - 1), 185 * ss, fill=255)
        im = Image.new('RGBA', (S, S), (0, 0, 0, 0))
        im.paste(t, (100 * ss, 100 * ss), m)
    return im.resize((px, px), Image.LANCZOS)

def swift(s):
    def col(h):
        h = h.lstrip('#')
        return 'rgb(%.3f, %.3f, %.3f)' % tuple(int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))
    out = ['// Generated by icon_art.py (1024 canvas, y down): layer name, colour, outlines.',
           f'let sky = {col(SKY)}', 'let artwork: [(String, CGColor, [[CGPoint]])] = [']
    for name, (light, _) in LAYERS.items():
        out.append(f'    ("{name}", {col(light)}, [')
        for p in rings(s[name]):
            out.append('        [' + ', '.join(f'CGPoint(x: {x:.1f}, y: {y:.1f})' for x, y in list(p.exterior.coords)[:-1]) + '],')
        out.append('    ]),')
    out.append(']')
    return '\n'.join(out) + '\n'

if __name__ == '__main__':
    out = sys.argv[1]
    s = write_svgs(out)
    with open(os.path.join(out, 'icon.json'), 'w') as f:
        json.dump(icon_json(), f, indent=2)
    with open(os.path.join(out, 'artwork.swift'), 'w') as f:
        f.write(swift(s))
    for dark in (False, True):
        for px in (1024, 128, 64, 32, 16):
            render(s, px, dark).save(os.path.join(out, f'icon-{px}{"-dark" if dark else ""}.png'))
