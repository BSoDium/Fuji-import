# Generates Fuji Cull's icon artwork: the Icon Composer layers (AppIcon.icon/Assets/*.svg), a flat SVG of the whole
# icon, PNG previews and the outlines make_icon.swift draws for the flat fallback.
# Needs Python 3 with shapely and Pillow:   python3 icon_art.py <out-folder>
# then copy <out>/Assets/*.svg and icon.json into AppIcon.icon/, and artwork.swift into make_icon.swift.
#
# The picture: a low sun behind a wide, dark Fuji with a broad summit; its snowcap, rimmed in rock, runs down in
# streaks that fan out with the slopes, the middle of the snow line dipping into a check mark. Full bleed: macOS cuts the shape and adds the glass, depth and shadows.
# The layers never overlap, so the order Icon Composer stacks them in doesn't change the picture.
import json, math, os, random, sys
from shapely.geometry import Polygon, Point, box
from PIL import Image, ImageDraw

SKY, SKY_DARK = '#F4E7CB', '#1B1A22'
LAYERS = {  # name: (light, dark)
    'sun': ('#EF5F56', '#D2504A'),
    'mountain': ('#201E26', '#3A3744'),
    'snow': ('#FFFFFF', '#ECEAF2'),
}

def flank(sign, n=60):
    # Wide, concave flanks from a broad summit, as Fuji stands: steep near the top, flattening out below.
    x0, y0 = (424, 468) if sign < 0 else (604, 450)
    return [(x0 + sign * 540 * t, y0 + 314 * t ** 0.68) for t in (i / n for i in range(n + 1))]

def y_on(fl, x):
    for (x0, y0), (x1, y1) in zip(fl, fl[1:]):
        if min(x0, x1) <= x <= max(x0, x1):
            return y0 + (y1 - y0) * (x - x0) / (x1 - x0)

def streak(x, y, width, length):
    """A valley of snow running down the slope from (x, y): it leans the way the slope falls (outward on the
    flanks, straight down in the middle) and bends a little as it goes, so it follows the mountain's curve."""
    lean = max(-1.0, min(1.0, (x - 512) / 380))
    a = math.radians(58 * lean)
    tip = (x + length * math.sin(a), y + length * math.cos(a))
    ctrl = (x + 0.55 * length * math.sin(a * 0.15), y + 0.55 * length * math.cos(a * 0.15))   # bends outward lower down
    def side(x0):
        start = (x0, y)
        c = (ctrl[0] + (x0 - x) * 0.35, ctrl[1])
        return [((1 - t) ** 2 * start[0] + 2 * (1 - t) * t * c[0] + t * t * tip[0],
                 (1 - t) ** 2 * start[1] + 2 * (1 - t) * t * c[1] + t * t * tip[1]) for t in (i / 8 for i in range(9))]
    left_side, right_side = side(x - width / 2), side(x + width / 2)
    return left_side + right_side[::-1][1:]

def shapes():
    left, right = flank(-1), flank(1)
    # A broad summit, slightly higher on the right, with a soft shoulder at each end: no teeth.
    summit = [(604, 450), (580, 445), (540, 448), (500, 453), (462, 459), (440, 462), (424, 468)]
    mountain = Polygon(summit + left[1:] + [(-80, 1100), (1104, 1100)] + right[::-1][:-1])
    mountain = mountain.buffer(-14, join_style=1).buffer(14, join_style=1)     # round the summit's shoulders
    # Snow line, left to right: a gentle edge between streaks; in the middle a short drop and a long climb, the
    # check mark.
    base = [(196, y_on(left, 196) + 6), (232, 640), (290, 646), (340, 636), (392, 618),
            (478, 704),                                    # the notch
            (556, 640), (640, 578), (700, 600), (760, 622), (814, 640), (872, y_on(right, 872) + 6)]
    base = [(x, y + 16) if 0 < i < len(base) - 1 else (x, y) for i, (x, y) in enumerate(base)]
    def base_y(x):
        return next(y0 + (y1 - y0) * (x - x0) / (x1 - x0) for (x0, y0), (x1, y1) in zip(base, base[1:]) if x0 <= x <= x1)
    # Valleys and cuts at uneven places and lengths, as snow lies on a real mountain. Seeded, so the icon is the same
    # every time it is generated; the middle of the line (the check mark) is left clean.
    rng = random.Random(7)
    clear = lambda x: not 410 <= x <= 572
    streaks, x = [], 214.0
    while x < 856:
        w = rng.uniform(12, 34)
        if clear(x) and clear(x + w):
            streaks.append((x + w / 2, w, rng.choice([rng.uniform(16, 40), rng.uniform(40, 80), rng.uniform(80, 120)])))
        x += w + rng.uniform(10, 46)
    line = [base[0]]
    for (x0, y0), (x1, y1) in zip(base, base[1:]):
        for sx, w, length in streaks:
            if x0 < sx <= x1:
                line += streak(sx, base_y(sx), w, length)
        line.append((x1, y1))
    above = Polygon([(-200, line[0][1])] + line + [(1300, line[-1][1]), (1300, -200), (-200, -200)]).buffer(0)
    # The rock shows as a dark rim all round the snow, as in a woodcut.
    snow = mountain.buffer(-16, join_style=1).intersection(above)
    # Thin cuts of rock running up into the snow from its lower edge, pointing back up the slope.
    for _ in range(11):
        x = rng.uniform(236, 850)
        if not clear(x):
            continue
        length = rng.choice([rng.uniform(18, 40), rng.uniform(40, 70), rng.uniform(70, 105)])
        half = rng.uniform(3, 8)
        a = math.radians(50 * max(-1.0, min(1.0, (x - 512) / 380)) + rng.uniform(-8, 8))
        edge = base_y(x) + 30
        tip = (x - length * math.sin(a) * 0.9, edge - 30 - length * math.cos(a))
        snow = snow.difference(Polygon([(x - half, edge), (x + half, edge), tip]))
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
