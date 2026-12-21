"""Generates Unwatched app icons from the owner's two source images.

usage: make_icons.py <icon-square.jpg> <icon-tv-wide.jpg> <out dir>
"""
import sys, os
import numpy as np
from PIL import Image, ImageFilter
from scipy import ndimage as ndi

square_src, wide_src, out = sys.argv[1:4]
os.makedirs(out, exist_ok=True)

# ---------- iPhone / iPad / Mac: 1024 square, white corners filled with the bezel cream ----------
sq = np.asarray(Image.open(square_src).convert('RGB')).astype(np.float32)
white = (sq > 236).all(axis=2)
lab, _ = ndi.label(white)
h, w, _ = sq.shape
corner_labels = {lab[0, 0], lab[0, w - 1], lab[h - 1, 0], lab[h - 1, w - 1]} - {0}
corners = np.isin(lab, list(corner_labels))
corners = ndi.binary_dilation(corners, iterations=3)
cream = np.median(sq[30:60, w // 2 - 200:w // 2 + 200].reshape(-1, 3), axis=0)
sq[corners] = cream
Image.fromarray(sq.clip(0, 255).astype(np.uint8)).resize((1024, 1024), Image.LANCZOS).save(f'{out}/icon-1024.png')

# ---------- tvOS: split into sage background and TV ----------
im = np.asarray(Image.open(wide_src).convert('RGB')).astype(np.float32)
H, W, _ = im.shape
rg = im[..., 0] - im[..., 1]
mask = ndi.binary_opening(rg > 6, iterations=2)
lab, n = ndi.label(mask)
sizes = ndi.sum(mask, lab, range(1, n + 1))
mask = ndi.binary_fill_holes(lab == (np.argmax(sizes) + 1))
# smooth the outline, then feather it a little
mask = ndi.gaussian_filter(mask.astype(np.float32), 2.5) > 0.5
alpha = ndi.gaussian_filter(ndi.binary_erosion(mask, iterations=1).astype(np.float32), 1.0)

ys, xs = np.where(mask)
tv_box = (xs.min(), ys.min(), xs.max() + 1, ys.max() + 1)
tv_cx, tv_cy = (tv_box[0] + tv_box[2]) / 2, (tv_box[1] + tv_box[3]) / 2
tv_h = tv_box[3] - tv_box[1]

# background: quadratic fit on pixels well away from the TV and its shadow
far = ~ndi.binary_dilation(mask, iterations=70)
yy, xx = np.mgrid[0:H, 0:W]
def basis(x, y):
    x = x / W - 0.5
    y = y / H - 0.5
    return np.stack([np.ones_like(x), x, y, x * x, y * y, x * y], axis=-1)
A = basis(xx[far], yy[far])
coef = [np.linalg.lstsq(A, im[..., c][far], rcond=None)[0] for c in range(3)]
resid = np.abs(np.stack([A @ coef[c] for c in range(3)], -1) - im[far]).mean()
print('background fit mean abs residual', round(float(resid), 2))

rng = np.random.default_rng(7)

def background(cw, chh, scale, cx, cy):
    """Background for a canvas; canvas px -> source px via scale, centred on the TV.
    Source coordinates are clamped, so the edges extend instead of stretching."""
    gy, gx = np.mgrid[0:chh, 0:cw].astype(np.float32)
    def soft(v, size):
        # monotone and smooth: linear-ish inside the source, levelling off just past its edges
        t = v / (size - 1) - 0.5
        return (0.5 + 0.5 * np.tanh(2 * t) / np.tanh(1.0)) * (size - 1)
    sx = soft(tv_cx + (gx - cx) * scale, W)
    sy = soft(tv_cy + (gy - cy) * scale, H)
    b = basis(sx, sy)
    img = np.stack([b @ coef[c] for c in range(3)], -1)
    img += rng.normal(0, 0.6, img.shape)  # a little grain against banding
    return img

def placed_tv(cw, chh, tv_height, cx, cy):
    """TV RGBA scaled so its height is tv_height, centred at (cx, cy) on the canvas."""
    s = tv_height / tv_h
    crop = (tv_box[0] - 4, tv_box[1] - 4, tv_box[2] + 4, tv_box[3] + 4)
    rgba = np.dstack([im, alpha * 255]).clip(0, 255).astype(np.uint8)
    tv = Image.fromarray(rgba, 'RGBA').crop(crop)
    tw, th = round(tv.width * s), round(tv.height * s)
    tv = tv.resize((tw, th), Image.LANCZOS)
    canvas = Image.new('RGBA', (cw, chh), (0, 0, 0, 0))
    canvas.paste(tv, (round(cx - tw / 2), round(cy - th / 2)))
    return canvas, s

def shadow_on(bg, front):
    """Soft drop shadow under the TV, baked into the background."""
    a = np.asarray(front)[..., 3].astype(np.float32) / 255
    hgt = bg.shape[0]
    off = int(hgt * 0.035)
    a = np.roll(a, off, axis=0)
    a = ndi.gaussian_filter(a, hgt * 0.03)
    return bg * (1 - 0.22 * a[..., None])

def save_rgb(arr, path):
    Image.fromarray(arr.clip(0, 255).astype(np.uint8), 'RGB').save(path)

def layers(cw, chh, name):
    tv_height = chh * 0.80
    cx, cy = cw / 2, chh / 2
    front, s = placed_tv(cw, chh, tv_height, cx, cy)
    bg = background(cw, chh, 1 / s, cx, cy)
    save_rgb(shadow_on(bg, front), f'{out}/{name}-back.png')
    front.save(f'{out}/{name}-front.png')

layers(400, 240, 'tv-icon')
layers(800, 480, 'tv-icon@2x')
layers(1280, 768, 'tv-icon-appstore')

def top_shelf(cw, chh, name):
    tv_height = chh * 0.72
    cx, cy = cw / 2, chh / 2
    front, s = placed_tv(cw, chh, tv_height, cx, cy)
    bg = shadow_on(background(cw, chh, 1 / s, cx, cy), front)
    f = np.asarray(front).astype(np.float32)
    a = f[..., 3:4] / 255
    save_rgb(bg * (1 - a) + f[..., :3] * a, f'{out}/{name}.png')

top_shelf(1920, 720, 'topshelf')
top_shelf(3840, 1440, 'topshelf@2x')
top_shelf(2320, 720, 'topshelf-wide')
top_shelf(4640, 1440, 'topshelf-wide@2x')
print('done')
