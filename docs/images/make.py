#!/usr/bin/env python3
"""Turns the pictures the apps draw of themselves into the ones the README shows.

  1. Run the "README pictures" workflow (.github/workflows/readme-shots.yml) and save the pictures it prints in its log.
  2. python3 docs/images/make.py RAW_DIR   (RAW_DIR has keep/, keep-2x/, import/ with the files as the log names them)

What it adds is only what a screenshot tool would: soft rounded corners with a clear background (the windows are
drawn square by the progress window's own snapshot), a shadow, and the live activity's parts laid out side by side.
The apps' own pixels are not touched. Needs Pillow.
"""
import glob, os, sys
from PIL import Image, ImageChops, ImageDraw, ImageFilter

RAW = sys.argv[1] if len(sys.argv) > 1 else "."
OUT = os.path.dirname(os.path.abspath(__file__))


def find(sub, *parts):
    hits = sorted(glob.glob(os.path.join(RAW, sub, "*" + "*".join(parts) + "*")))
    if not hits:
        sys.exit(f"missing {sub}: {parts}")
    return Image.open(hits[0]).convert("RGBA")


def clip(im, radius):
    """Clear corners, unless the picture already has them (the window server's own)."""
    if im.getpixel((0, 0))[3] < 255:
        return im
    mask = Image.new("L", (im.width * 4, im.height * 4), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, mask.width - 1, mask.height - 1), radius * 4, fill=255)
    out = im.copy()
    out.putalpha(ImageChops.multiply(im.getchannel("A"), mask.resize(im.size, Image.LANCZOS)))
    return out


def lights(im):
    """Fuji Keep's three window buttons in colour. The build machine draws its windows as if they were behind
    another one, with grey buttons; a window in use has these. Nothing else in the picture is touched."""
    k = im.width / 2560                      # measured on the 2x picture: 28 px discs centred at x 51.5, 97.5, 143.5, y 51.5
    big = 8
    layer = Image.new("RGBA", (im.width * big, 110 * k * big and int(110 * k * big)), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    for cx, fill, edge in ((51.5, (255, 95, 87), (225, 62, 55)), (97.5, (254, 188, 46), (222, 161, 35)), (143.5, (40, 200, 64), (30, 170, 48))):
        r = 14 * k * big
        c = (cx * k * big, 51.5 * k * big)
        d.ellipse((c[0] - r, c[1] - r, c[0] + r, c[1] + r), fill=edge + (255,))
        r2 = r - 1.2 * k * big
        d.ellipse((c[0] - r2, c[1] - r2, c[0] + r2, c[1] + r2), fill=fill + (255,))
    layer = layer.resize((im.width, layer.height // big), Image.LANCZOS)
    out = im.copy()
    # clear the grey discs first with the toolbar's own colour just outside them, then lay the coloured ones on
    for cx in (51.5, 97.5, 143.5):
        r = int(16 * k)
        ys = int(51.5 * k) - r
        box = (int(cx * k) - r, ys, int(cx * k) + r, ys + 2 * r)
        strip = im.crop((box[0], ys, box[0] + 1, ys + 2 * r)).resize((2 * r, 2 * r))
        out.paste(strip, box[:2])
    out.alpha_composite(layer)
    return out


def lift(im, blur=28, dy=14, opacity=70, pad=64):
    """The picture on a clear canvas with the soft shadow macOS gives a window."""
    canvas = Image.new("RGBA", (im.width + 2 * pad, im.height + 2 * pad), (0, 0, 0, 0))
    shade = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    shade.paste((0, 0, 0, opacity), (pad, pad + dy), im.getchannel("A"))
    canvas.alpha_composite(shade.filter(ImageFilter.GaussianBlur(blur)))
    canvas.alpha_composite(im, (pad, pad))
    return canvas


def trim(im):
    box = im.getchannel("A").point(lambda a: 255 if a > 2 else 0).getbbox()
    return im.crop(box) if box else im


def save_png(im, name):
    im.save(os.path.join(OUT, name), optimize=True)
    print(name, im.size)


def save_webp(im, name, q=90):
    im.save(os.path.join(OUT, name), quality=q, method=6)
    print(name, im.size, os.path.getsize(os.path.join(OUT, name)) // 1024, "KB")


# Fuji Import's progress window
for look in ("light", "dark"):
    for state in ("copying", "uploading", "safe"):
        w = clip(find("import", f"status-{state}-{look}"), 36)
        save_png(lift(w), f"import-{state}-{look}.png")

# The live activity: the menu bar pill in each state, and the panel it opens
for look in ("light", "dark"):
    states = ("copying", "uploading", "safe", "problem")
    pills = [find("import", f"activity-{s}-pill-bare") for s in states]
    gap = 48
    sheet = Image.new("RGBA", (max(p.width for p in pills) * 2 + gap, pills[0].height * 2 + gap), (0, 0, 0, 0))
    for i, p in enumerate(pills):
        sheet.alpha_composite(p, ((i % 2) * (pills[0].width + gap), (i // 2) * (pills[0].height + gap)))
    if look == "dark":      # the pill is always dark: on a dark page it needs an edge
        edge = ImageChops.subtract(sheet.filter(ImageFilter.MaxFilter(5)).getchannel("A"), sheet.getchannel("A"))
        ring = Image.new("RGBA", sheet.size, (255, 255, 255, 0)); ring.putalpha(edge.point(lambda a: a // 5))
        sheet = Image.alpha_composite(ring, sheet)
    save_png(lift(trim(sheet), blur=10, dy=4, opacity=40, pad=24), f"live-pills-{look}.png")
    for s in ("uploading",):
        save_png(lift(trim(find("import", f"activity-{s}-panel-bare-{look}")), blur=22, dy=10, opacity=60, pad=48), f"live-panel-{s}-{look}.png")

# Fuji Keep: the window drawn by itself at 2x if there is such a picture, else the window server's own (1x, clear corners)
for look in ("light", "dark"):
    for name, src in (("marked", "marked"), ("details", "details-burst")):
        # (the details panel keeps the window server's own picture: vibrancy only draws right there)
        folder = "keep-2x" if src != "details-burst" and glob.glob(os.path.join(RAW, "keep-2x", f"*{src}-{look}*")) else "keep"
        im = clip(lights(find(folder, f"{src}-{look}")), 52 if folder == "keep-2x" else 26)
        save_webp(lift(im, blur=30, dy=16, opacity=80), f"keep-{name}-{look}.webp")
    save_webp(lift(lights(find("keep", f"trash-{look}", "trash-dialog")), blur=30, dy=16, opacity=80), f"keep-trash-{look}.webp")


# The progress window, filmed on the build machine (import-light.mov, import-dark.mov in RAW/film): cut to the window,
# clear round corners where the desktop was, a shadow, and looped as an animated WebP, which GitHub plays inline.
def film(look, fps=20, hold_end=2.5):
    import numpy as np, subprocess, tempfile
    src = sorted(glob.glob(os.path.join(RAW, "film", f"*import-{look}.mov")))
    if not src:
        return
    tmp = tempfile.mkdtemp()
    # the window sits in this part of the 1600x1200 screen (the menu bar and Dock are outside it)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", src[0], "-vf", f"fps={fps},crop=1000:650:300:150",
                    os.path.join(tmp, "f%04d.png")], check=True)
    names = sorted(glob.glob(os.path.join(tmp, "f*.png")))
    frames, present = [], []
    for n in names:
        im = Image.open(n).convert("RGB")
        a = np.array(im).max(axis=2) > 6
        frames.append(im)
        present.append(int(a.sum()))
    on = [i for i, p in enumerate(present) if p > 60000]
    first, last = on[0], on[-1]
    stop = last - int(1.2 * fps)             # the window closes by itself a few seconds after the end: stop before that
    sel = frames[max(0, first - 3): stop]
    masks = [np.array(f).max(axis=2) > 6 for f in sel]
    boxes = []
    for m in masks:
        ys, xs = np.where(m)
        boxes.append((xs.min(), ys.min(), xs.max() + 1, ys.max() + 1) if len(xs) > 5000 else None)
    real = [b for b in boxes if b]
    ox, oy = min(b[0] for b in real), min(b[1] for b in real)
    cw, ch = max(b[2] for b in real) - ox, max(b[3] for b in real) - oy
    pad = 64
    out = []
    for f, b in zip(sel, boxes):
        canvas = Image.new("RGBA", (cw, ch), (0, 0, 0, 0))
        if b:                                 # the window as it is now: it changes height with what it says
            w = f.crop(b).convert("RGBA")
            full = Image.new("L", w.size, 0)
            ImageDraw.Draw(full).rounded_rectangle((0, 0, w.width - 1, w.height - 1), 36, fill=255)
            w.putalpha(full.filter(ImageFilter.GaussianBlur(0.5)))
            canvas.alpha_composite(w, (b[0] - ox, b[1] - oy))
        out.append(lift(canvas))
    name = os.path.join(OUT, f"import-{look}.webp")
    out[0].save(name, save_all=True, append_images=out[1:], duration=int(1000 / fps), loop=0, quality=80, method=4, lossless=False)
    print(f"import-{look}.webp", out[0].size, len(out), "frames", os.path.getsize(name) // 1024, "KB")


for look in ("light", "dark"):
    film(look)
