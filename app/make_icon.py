# Draws the Hushprint icon (1024x1024 PNG): a noisy waveform that turns into a clean one.
# usage: python3 make_icon.py out.png   (needs Pillow and numpy)
import sys, math
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

S = 2048  # draw at 2x, scale down for smooth edges
img = Image.new('RGBA', (S, S), (0, 0, 0, 0))
# rounded square body with a vertical gradient
inset, rad = 200, 370
grad = np.zeros((S, S, 4), np.uint8)
top, bot = np.array([0x1f, 0x3d, 0x5c]), np.array([0x0c, 0x16, 0x22])
for y in range(S):
    t = min(max((y - inset) / (S - 2 * inset), 0), 1)
    grad[y, :, :3] = (top * (1 - t) + bot * t).astype(np.uint8)
grad[:, :, 3] = 255
mask = Image.new('L', (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([inset, inset, S - inset, S - inset], rad, fill=255)
shadow = Image.new('RGBA', (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle([inset, inset + 24, S - inset, S - inset + 24], rad, fill=(0, 0, 0, 120))
shadow = shadow.filter(ImageFilter.GaussianBlur(28))
img.alpha_composite(shadow)
body = Image.fromarray(grad, 'RGBA'); body.putalpha(mask)
img.alpha_composite(body)

d = ImageDraw.Draw(img)
x0, x1, cy, amp = inset + 150, S - inset - 150, S / 2, 330
rng = np.random.default_rng(7)
n = 420
xs = np.linspace(x0, x1, n)
t = np.linspace(0, 1, n)
sig = np.sin(2 * math.pi * 3.2 * t) * (0.55 + 0.45 * np.sin(math.pi * t))
noise = rng.normal(0, 1, n)
noise = np.convolve(noise, np.ones(4) / 4, 'same') * 1.3
fade = np.clip((0.62 - t) / 0.3, 0, 1)          # noise fades out towards the right
y = cy - amp * (sig * 0.85 + noise * 0.55 * fade)
pts = list(zip(xs, y))
# draw in short overlapping chunks so the colour can run from grey-blue (noisy) to teal (clean)
step = 6
for i in range(0, n - 1, step):
    k = t[min(i + step // 2, n - 1)]
    a = min(max((k - 0.25) / 0.45, 0), 1)
    c = tuple(int(v) for v in (np.array([0x8b, 0x99, 0xab]) * (1 - a) + np.array([0x3f, 0xe0, 0xcc]) * a))
    w = int(26 + 12 * a)
    d.line(pts[i:min(i + step + 1, n)], fill=c + (255,), width=w, joint='curve')
    q = pts[i]; d.ellipse([q[0] - w / 2, q[1] - w / 2, q[0] + w / 2, q[1] + w / 2], fill=c + (255,))
for p, c in ((pts[0], (0x8b, 0x99, 0xab, 255)), (pts[-1], (0x3f, 0xe0, 0xcc, 255))):
    d.ellipse([p[0] - 19, p[1] - 19, p[0] + 19, p[1] + 19], fill=c)
img = img.resize((1024, 1024), Image.LANCZOS)
img.save(sys.argv[1])
