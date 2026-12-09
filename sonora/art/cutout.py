"""Make the app icon's white background transparent, keeping the art as drawn.

  python cutout.py sonora_icon.jpg icon-master.png

Everything that isn't the solid object (background, the orange glow, soft edges) gets
"white to alpha": each pixel becomes the colour that, laid over white, gives the
original, with the least opacity that can. So the glow stays the same glow over any
background. The object itself (anything strongly non-white, plus whatever it encloses,
like highlights in the glass tubes) stays fully opaque and untouched. The result is
cropped to the art and centred on a transparent square at the art's own resolution
(no upscaling; every icon size is scaled down from it).
Needs Pillow, NumPy, SciPy.
"""
import sys
import numpy as np
from PIL import Image
from scipy import ndimage

src, out = sys.argv[1], sys.argv[2]
rgb = np.asarray(Image.open(src).convert('RGB')).astype(np.float64) / 255.0

# The JPEG's white isn't exactly 255: take the background level from the border.
border = np.concatenate([rgb[:8].reshape(-1, 3), rgb[-8:].reshape(-1, 3),
                         rgb[:, :8].reshape(-1, 3), rgb[:, -8:].reshape(-1, 3)])
white = np.percentile(border, 50, axis=0)
orig = rgb
rgb = np.clip(rgb / white, 0.0, 1.0)

# white -> alpha (GIMP's "colour to alpha" against white)
alpha = np.clip(np.max(1.0 - rgb, axis=2), 0.0, 1.0)

# The solid object: anything clearly non-white, closed up so the glass tubes' outlines
# seal, with everything it encloses (light glass, highlights) filled in.
lum = rgb @ np.array([0.299, 0.587, 0.114])
raw = (alpha > 0.30) | (lum < 0.80)
enclosed = ndimage.binary_fill_holes(raw)            # what the art itself surrounds
core = ndimage.binary_closing(raw, structure=np.ones((3, 3)), iterations=10)
core = ndimage.binary_fill_holes(core)
# ...except pockets of the white background that only the closing walled in (e.g.
# between a tube and the plate): pure-white patches not surrounded by the art itself
# stay background. Highlights inside the glass are surrounded, so they stay.
pure, n = ndimage.label(core & (alpha < 0.03))
if n:
    ids = np.arange(1, n + 1)
    sizes = ndimage.sum(np.ones_like(alpha), pure, index=ids)
    inside = ndimage.mean(enclosed.astype(float), pure, index=ids)
    core &= ~np.isin(pure, ids[(sizes >= 20) & (inside < 0.5)])
core = ndimage.binary_erosion(core, iterations=2)    # keep its antialiased rim soft

safe = np.maximum(alpha, 1e-6)[..., None]
colour = np.clip((rgb - (1.0 - safe)) / safe, 0.0, 1.0)
colour[core] = orig[core]
alpha[core] = 1.0
alpha[alpha < 2.0 / 255] = 0.0                       # JPEG noise in the white

rgba = np.dstack([colour, alpha])

# crop to what's visible, centre on a square with a small margin
ys, xs = np.where(alpha > 12.0 / 255)
y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
crop = rgba[y0:y1, x0:x1]
h, w = crop.shape[:2]
side = int(max(h, w) * 1.04)
canvas = np.zeros((side, side, 4))
oy, ox = (side - h) // 2, (side - w) // 2
canvas[oy:oy + h, ox:ox + w] = crop

img = Image.fromarray((canvas * 255.0 + 0.5).astype(np.uint8))
img.save(out)                                        # native size: icons are only scaled down
print('art %dx%d at (%d,%d) -> %dx%d square' % (w, h, x0, y0, side, side))
