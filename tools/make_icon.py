#!/usr/bin/env python3
"""Draws the app icon into Resources/AppIcon.iconset: selection corners with a red record dot on graphite.
Flat layers only: on macOS 26 the system adds the glass highlight and shadow itself. Needs Pillow."""
import os
from PIL import Image, ImageDraw
S = 4096; k = S / 1024
def q(v): return int(round(v * k))
def vgrad(w, h, top, bottom):
    g = Image.new("RGB", (1, h))
    for y in range(h):
        t = y / (h - 1)
        g.putpixel((0, y), tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return g.resize((w, h))
bg = vgrad(S, S, (58, 64, 80), (22, 24, 32)).convert("RGBA")
d = ImageDraw.Draw(bg)
# selection corners
W = q(34); L = q(150); a, b = q(250), q(774)
def bar(x0, y0, x1, y1):
    d.rounded_rectangle((min(x0, x1), min(y0, y1), max(x0, x1), max(y0, y1)), radius=W // 2, fill=(255, 255, 255, 255))
for (x, y, sx, sy) in [(a, a, 1, 1), (b, a, -1, 1), (a, b, 1, -1), (b, b, -1, -1)]:
    bar(x - W // 2 * sx, y - W // 2 * sy, x + L * sx, y + W // 2 * sy)   # horizontal arm
    bar(x - W // 2 * sx, y - W // 2 * sy, x + W // 2 * sx, y + L * sy)   # vertical arm
# record dot with a soft ring
c = q(512)
d.ellipse((c - q(168), c - q(168), c + q(168), c + q(168)), fill=(120, 44, 48, 255))
d.ellipse((c - q(128), c - q(128), c + q(128), c + q(128)), fill=(255, 69, 58, 255))
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle((q(100), q(100), q(924), q(924)), radius=q(185), fill=255)
out = Image.new("RGBA", (S, S), (0, 0, 0, 0)); out.paste(bg, (0, 0), mask)
root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Resources", "AppIcon.iconset")
os.makedirs(root, exist_ok=True)
for s in (16, 32, 128, 256, 512):
    for m in (1, 2):
        n = f"icon_{s}x{s}{'@2x' if m == 2 else ''}.png"
        out.resize((s * m, s * m), Image.LANCZOS).save(os.path.join(root, n))
out.resize((512, 512), Image.LANCZOS).save("/tmp/clip_icon_preview.png")
print("ok")
