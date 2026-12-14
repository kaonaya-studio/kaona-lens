"""Write a synthetic Eternal-like LUT so the iOS app has something to load on day one.

This is NOT a measurement. It is a hand-built approximation from the published
description of the look (marked contrast, deep blacks, strong saturation, slight
magenta cast, cinematic highlight roll-off). Replace it with the fitted
eternal.cube as soon as you have shot the pairs.

    python make_placeholder_lut.py --out ../ios/Kaona/Resources/Looks
"""

import argparse
import os

import numpy as np

import lutlib


def eternal_ish(rgb):
    x = np.clip(rgb, 0.0, 1.0)
    s = 0.25 * x + 0.75 * (x * x * (3.0 - 2.0 * x))          # filmic S-curve
    lum = s @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
    s = lum[..., None] + (s - lum[..., None]) * 1.28          # saturation
    shadow = np.clip(1.0 - lum, 0.0, 1.0)[..., None] ** 2
    s = s + shadow * np.array([0.035, -0.012, 0.028], np.float32)  # magenta shadows
    s = np.where(s > 0.85, 0.85 + (s - 0.85) * 0.75, s)       # highlight roll-off
    return np.clip(s, 0.0, 1.0)


def neutral_ish(rgb):
    """A gentle house look: slight contrast, no colour shift. Useful A/B reference."""
    x = np.clip(rgb, 0.0, 1.0)
    return np.clip(0.6 * x + 0.4 * (x * x * (3.0 - 2.0 * x)), 0.0, 1.0)


def monochrome_ish(rgb):
    lum = np.clip(rgb, 0, 1) @ np.array([0.23, 0.68, 0.09], dtype=np.float32)
    lum = np.clip(0.15 * lum + 0.85 * (lum * lum * (3.0 - 2.0 * lum)), 0, 1)
    return np.repeat(lum[..., None], 3, axis=-1)


def _luma(x):
    return x @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)


def _saturate(x, amount):
    lum = _luma(x)[..., None]
    return lum + (x - lum) * amount


def contemporary_ish(rgb):
    """Cool, restrained, blacks lifted the way a modern print leaves them."""
    x = np.clip(rgb, 0.0, 1.0)
    s = 0.55 * x + 0.45 * (x * x * (3.0 - 2.0 * x))
    s = _saturate(s, 0.88)
    lum = _luma(s)[..., None]
    s = s + (1.0 - lum) ** 2 * np.array([-0.010, 0.004, 0.030], np.float32)
    s = 0.045 + s * 0.955                                  # lifted black point
    return np.clip(s, 0.0, 1.0)


def classic_ish(rgb):
    """Warm, softer contrast, a little colour held back - a printed look."""
    x = np.clip(rgb, 0.0, 1.0)
    s = 0.5 * x + 0.5 * (x * x * (3.0 - 2.0 * x))
    s = _saturate(s, 0.92)
    lum = _luma(s)[..., None]
    s = s + lum * np.array([0.030, 0.012, -0.022], np.float32)
    s = np.where(s > 0.80, 0.80 + (s - 0.80) * 0.80, s)
    return np.clip(s, 0.0, 1.0)


def blue_ish(rgb):
    """Cold shadows against neutral highlights, the night-scene look."""
    x = np.clip(rgb, 0.0, 1.0)
    s = 0.35 * x + 0.65 * (x * x * (3.0 - 2.0 * x))
    lum = _luma(s)[..., None]
    shadow = np.clip(1.0 - lum, 0.0, 1.0) ** 2
    s = s + shadow * np.array([-0.030, 0.000, 0.075], np.float32)
    s = _saturate(s, 1.05)
    return np.clip(s, 0.0, 1.0)


def sepia_ish(rgb):
    """Monochrome carried on a warm base rather than a neutral one."""
    lum = _luma(np.clip(rgb, 0, 1))
    lum = np.clip(0.2 * lum + 0.8 * (lum * lum * (3.0 - 2.0 * lum)), 0, 1)
    tint = np.array([1.06, 0.94, 0.78], dtype=np.float32)
    return np.clip(lum[..., None] * tint, 0.0, 1.0)


def monochrome_hard_ish(rgb):
    """Deep blacks, held highlights - the high-contrast black and white."""
    lum = np.clip(rgb, 0, 1) @ np.array([0.20, 0.72, 0.08], dtype=np.float32)
    lum = np.clip((lum - 0.06) / 0.90, 0.0, 1.0)
    lum = lum * lum * (3.0 - 2.0 * lum)
    lum = lum * lum * (3.0 - 2.0 * lum)
    return np.repeat(np.clip(lum, 0, 1)[..., None], 3, axis=-1)


LOOKS = {
    "eternal": ("Eternal", eternal_ish),
    "contemporary": ("Contemporary", contemporary_ish),
    "classic": ("Classic", classic_ish),
    "blue": ("Blue", blue_ish),
    "sepia": ("Sepia", sepia_ish),
    "monochrome": ("Monochrome", monochrome_ish),
    "monochrome_hard": ("Monochrome HC", monochrome_hard_ish),
    "house_neutral": ("House Neutral", neutral_ish),
}


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default="../ios/Kaona/Resources/Looks")
    ap.add_argument("--size", type=int, default=33)
    args = ap.parse_args()

    os.makedirs(args.out, exist_ok=True)
    grid = lutlib.identity_lut(args.size)
    flat = grid.reshape(-1, 3)

    for name, (title, fn) in LOOKS.items():
        lut = fn(flat).reshape(args.size, args.size, args.size, 3)
        path = os.path.join(args.out, f"{name}.cube")
        lutlib.write_cube(path, lut, title=title)
        de = lutlib.delta_e_srgb(flat, lut.reshape(-1, 3))
        print(f"  {name}.cube  ({title})  strength dE00 mean {de.mean():.2f}")

    print(f"\n  wrote {len(LOOKS)} LUTs to {os.path.abspath(args.out)}")


if __name__ == "__main__":
    main()
