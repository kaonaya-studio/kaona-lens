"""Check a fitted LUT against a HELD-OUT pair it was not fitted on.

This is the experiment that answers the real question: is the look a global
per-pixel colour transform, or does it adapt to image content?

    dE00 mean < ~1.0   -> global transform, your LUT is a faithful reproduction
    dE00 mean 1-2.5    -> close; likely a mild extra stage (local contrast, or a
                          slightly different base render between the two shots)
    dE00 mean > ~3      -> content-adaptive processing; a single LUT will not
                          reproduce it and a local tone-mapping stage is needed

Usage:
    python validate_lut.py --lut ../luts/eternal.cube --off off_scene.jpg --on on_scene.jpg
"""

import argparse
import os

import numpy as np
from PIL import Image

import lutlib

Image.MAX_IMAGE_PIXELS = None


def load(path):
    img = Image.open(path)
    if img.mode != "RGB":
        img = img.convert("RGB")
    return np.asarray(img, dtype=np.float32) / 255.0


def heatmap(de, vmax):
    """Black -> yellow -> red ramp of per-pixel dE00."""
    t = np.clip(de / max(vmax, 1e-6), 0.0, 1.0)
    r = np.clip(t * 2.0, 0, 1)
    g = np.clip(t * 2.0, 0, 1) * np.clip(2.0 - t * 2.0, 0, 1)
    b = np.zeros_like(t)
    return np.stack([r, g, b], axis=-1)


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--lut", required=True)
    ap.add_argument("--off", required=True, help="held-out export, look off")
    ap.add_argument("--on", required=True, help="held-out export, look at 100%")
    ap.add_argument("--report-dir", default=None,
                    help="write predicted image + error heatmap here")
    ap.add_argument("--heatmap-max", type=float, default=5.0)
    args = ap.parse_args()

    lut = lutlib.read_cube(args.lut)
    off = load(args.off)
    on = load(args.on)
    if off.shape != on.shape:
        raise SystemExit(f"shape mismatch: {off.shape} vs {on.shape}")

    pred = lutlib.apply_lut(off, lut)
    de = lutlib.delta_e_srgb(pred, on)
    de_baseline = lutlib.delta_e_srgb(off, on)

    print(f"LUT {os.path.basename(args.lut)} (size {lut.shape[0]}) on "
          f"{os.path.basename(args.off)} -> {os.path.basename(args.on)}")
    print(f"  look strength (off vs on):   dE00 mean {de_baseline.mean():7.3f}  "
          f"p95 {np.percentile(de_baseline, 95):7.3f}")
    print(f"  residual  (predicted vs on): dE00 mean {de.mean():7.3f}  "
          f"median {np.median(de):7.3f}  p95 {np.percentile(de, 95):7.3f}  "
          f"max {de.max():7.3f}")
    explained = 1.0 - de.mean() / max(de_baseline.mean(), 1e-9)
    print(f"  look reproduced: {explained*100:.2f}%")

    m = de.mean()
    if m < 1.0:
        print("\n  => Global transform. The LUT is a faithful reproduction; ship it.")
    elif m < 2.5:
        print("\n  => Very close. Try more/denser pairs before assuming a second stage.")
    else:
        print("\n  => Content-adaptive processing detected. A single 3D LUT is not enough:")
        print("     add a local contrast / tone-mapping stage, or fit per-exposure LUTs.")

    if args.report_dir:
        os.makedirs(args.report_dir, exist_ok=True)
        base = os.path.splitext(os.path.basename(args.off))[0]
        p1 = os.path.join(args.report_dir, f"{base}_predicted.png")
        p2 = os.path.join(args.report_dir, f"{base}_error.png")
        Image.fromarray((np.clip(pred, 0, 1) * 255 + 0.5).astype(np.uint8)).save(p1)
        Image.fromarray((heatmap(de, args.heatmap_max) * 255 + 0.5).astype(np.uint8)).save(p2)
        print(f"\n  wrote {p1}")
        print(f"  wrote {p2}  (black = match, red = dE00 >= {args.heatmap_max})")


if __name__ == "__main__":
    main()
