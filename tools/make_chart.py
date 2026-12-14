"""Generate the calibration charts you display fullscreen and photograph with Leica LUX.

Two charts, two purposes:

  chart_cube.png  - dense discrete coverage of the whole RGB cube (blocks of flat colour)
  chart_ramps.png - smooth continuous coverage of the perceptually important regions
                    (hue x saturation planes at several values, neutrals, skin tones)

We never decode these charts from the photograph. They only need to put a large
number of distinct colours in front of the sensor: the actual measurement comes
from comparing two exports of the *same* photo (look off vs look on), which are
aligned pixel for pixel. Screen colour accuracy, lens blur, moire and reflections
are therefore irrelevant to correctness.

Usage:
    python make_chart.py --out ../charts --width 3840 --height 2160
"""

import argparse
import colorsys
import os

import numpy as np
from PIL import Image


def make_cube_chart(width, height, cube_size):
    """Lay out cube_size^3 flat colour blocks in a grid that fills width x height."""
    total = cube_size ** 3
    # Choose a tile grid whose aspect ratio is close to the display's.
    best = None
    for cols in range(1, total + 1):
        rows = -(-total // cols)
        tw, th = width / cols, height / rows
        if tw < 4 or th < 4:
            continue
        side = min(tw, th)
        waste = abs(tw - th) / max(tw, th)
        score = (side, -waste)
        if best is None or score > best[0]:
            best = (score, cols, rows)
    if best is None:
        raise SystemExit(f"cube_size={cube_size} needs a bigger canvas")
    _, cols, rows = best

    ramp = np.linspace(0.0, 1.0, cube_size, dtype=np.float32)
    r, g, b = np.meshgrid(ramp, ramp, ramp, indexing="ij")
    colors = np.stack([r, g, b], axis=-1).reshape(-1, 3)

    tw = width // cols
    th = height // rows
    canvas = np.zeros((height, width, 3), dtype=np.float32)
    for idx, c in enumerate(colors):
        cy, cx = divmod(idx, cols)
        canvas[cy * th:(cy + 1) * th, cx * tw:(cx + 1) * tw] = c
    return canvas, cols, rows, tw, th


def make_ramps_chart(width, height):
    """Bands of hue x saturation at descending value, plus neutral and skin rows."""
    canvas = np.zeros((height, width, 3), dtype=np.float32)
    values = [1.0, 0.85, 0.7, 0.55, 0.4, 0.25, 0.12]
    n_bands = len(values) + 2
    band_h = height // n_bands

    x = np.linspace(0.0, 1.0, width, dtype=np.float32)

    for i, v in enumerate(values):
        y = np.linspace(1.0, 0.0, band_h, dtype=np.float32)  # sat top -> bottom
        hh, ss = np.meshgrid(x, y)
        # HSV -> RGB, vectorised
        h6 = hh * 6.0
        k = np.floor(h6).astype(np.int32) % 6
        f = h6 - np.floor(h6)
        p = v * (1 - ss)
        q = v * (1 - ss * f)
        t = v * (1 - ss * (1 - f))
        vv = np.full_like(p, v)
        r = np.select([k == 0, k == 1, k == 2, k == 3, k == 4, k == 5], [vv, q, p, p, t, vv])
        g = np.select([k == 0, k == 1, k == 2, k == 3, k == 4, k == 5], [t, vv, vv, q, p, p])
        b = np.select([k == 0, k == 1, k == 2, k == 3, k == 4, k == 5], [p, p, t, vv, vv, q])
        canvas[i * band_h:(i + 1) * band_h] = np.stack([r, g, b], axis=-1)

    # Neutral ramp (black -> white), full band.
    y0 = len(values) * band_h
    canvas[y0:y0 + band_h] = np.stack([x, x, x], axis=-1)[None, :, :].repeat(band_h, axis=0)

    # Skin-tone sweep: the region where Eternal is reported to swing hardest.
    y0 += band_h
    rest = height - y0
    skin_anchors = [
        (0.98, 0.86, 0.76), (0.94, 0.78, 0.66), (0.88, 0.69, 0.56),
        (0.78, 0.58, 0.45), (0.65, 0.46, 0.34), (0.50, 0.34, 0.25),
        (0.36, 0.24, 0.18), (0.24, 0.16, 0.12),
    ]
    anchors = np.asarray(skin_anchors, dtype=np.float32)
    pos = np.linspace(0, len(anchors) - 1, width, dtype=np.float32)
    lo = np.clip(np.floor(pos).astype(np.int32), 0, len(anchors) - 2)
    frac = (pos - lo)[:, None]
    row = anchors[lo] * (1 - frac) + anchors[lo + 1] * frac
    # Vary exposure vertically so we sample around each skin tone too.
    scale = np.linspace(1.25, 0.55, rest, dtype=np.float32)[:, None, None]
    canvas[y0:] = np.clip(row[None, :, :] * scale, 0.0, 1.0)

    return canvas


def save(canvas, path):
    img = Image.fromarray(np.clip(canvas * 255.0 + 0.5, 0, 255).astype(np.uint8), mode="RGB")
    img.save(path, icc_profile=None)
    print(f"  wrote {path}  ({img.width}x{img.height})")


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default="../charts", help="output directory")
    ap.add_argument("--width", type=int, default=3840)
    ap.add_argument("--height", type=int, default=2160)
    ap.add_argument("--cube-size", type=int, default=24,
                    help="cube_size^3 flat blocks in chart_cube (24 -> 13824 colours)")
    args = ap.parse_args()

    os.makedirs(args.out, exist_ok=True)
    print(f"Charts for a {args.width}x{args.height} display:")

    cube, cols, rows, tw, th = make_cube_chart(args.width, args.height, args.cube_size)
    save(cube, os.path.join(args.out, "chart_cube.png"))
    print(f"    {args.cube_size**3} colours in a {cols}x{rows} grid of {tw}x{th}px blocks")

    save(make_ramps_chart(args.width, args.height), os.path.join(args.out, "chart_ramps.png"))

    print("\nShooting protocol -- see README.md, but in short:")
    print("  * display fullscreen, 100% zoom, no Night Light / True Tone / HDR, dark room")
    print("  * shoot each chart with Leica LUX, look OFF, grain 0, tripod not required")
    print("  * export each shot TWICE: look off, then Eternal at 100% / grain 0")
    print("  * check exposure: the white patch must not clip (aim -0.3 to -0.7 EV)")


if __name__ == "__main__":
    main()
