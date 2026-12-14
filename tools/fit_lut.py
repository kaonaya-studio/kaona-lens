"""Fit a 3D LUT from pixel-aligned before/after image pairs.

Each pair is two exports of the *same* photo: one with the look off (input) and
one with the look applied at 100% (output). Because the two files differ only by
the colour transform, every pixel coordinate gives one exact sample of that
transform. Enough samples across the RGB cube reconstruct it as a 3D LUT.

Usage:
    python fit_lut.py --pair off_cube.jpg  on_cube.jpg \
                      --pair off_ramps.jpg on_ramps.jpg \
                      --out ../luts/eternal.cube --title "Eternal 100"
"""

import argparse
import os

import numpy as np
from PIL import Image

import lutlib

Image.MAX_IMAGE_PIXELS = None


def load_rgb(path):
    img = Image.open(path)
    if img.mode != "RGB":
        img = img.convert("RGB")
    return np.asarray(img, dtype=np.uint8)


def load_pairs(pairs, max_samples, seed):
    rng = np.random.default_rng(seed)
    per_pair = max(1, max_samples // max(1, len(pairs)))
    ins, outs = [], []

    for src, dst in pairs:
        a = load_rgb(src)
        b = load_rgb(dst)
        if a.shape != b.shape:
            raise SystemExit(
                f"shape mismatch: {os.path.basename(src)} {a.shape} vs "
                f"{os.path.basename(dst)} {b.shape}\n"
                "Both files must be two exports of the SAME photo, same crop and "
                "same resolution."
            )
        n_px = a.shape[0] * a.shape[1]
        a = a.reshape(-1, 3)
        b = b.reshape(-1, 3)

        clipped = float(np.mean(a.max(axis=1) >= 254))
        crushed = float(np.mean(a.min(axis=1) <= 1))
        flag = "  <-- reshoot darker" if clipped > 0.02 else ""
        print(f"  {os.path.basename(src)}: {n_px/1e6:.1f} Mpx, "
              f"{clipped*100:.2f}% near-clipped, {crushed*100:.2f}% near-black{flag}")

        if n_px > per_pair:
            idx = rng.choice(n_px, size=per_pair, replace=False)
            a, b = a[idx], b[idx]

        ins.append(a.astype(np.float32) / 255.0)
        outs.append(b.astype(np.float32) / 255.0)

    return np.concatenate(ins), np.concatenate(outs)


def splat(src, dst, n, weights=None):
    """Trilinear scatter of samples into an (n,n,n,3) accumulator + weight grid."""
    g = np.clip(src, 0.0, 1.0) * (n - 1)
    i0 = np.minimum(np.floor(g).astype(np.int32), n - 2)
    f = g - i0

    acc = np.zeros(n ** 3 * 3, dtype=np.float64).reshape(n ** 3, 3)
    wsum = np.zeros(n ** 3, dtype=np.float64)
    base = weights if weights is not None else 1.0

    for dr in (0, 1):
        wr = f[:, 0] if dr else 1.0 - f[:, 0]
        for dg in (0, 1):
            wg = f[:, 1] if dg else 1.0 - f[:, 1]
            for db in (0, 1):
                wb = f[:, 2] if db else 1.0 - f[:, 2]
                w = (wr * wg * wb) * base
                flat = ((i0[:, 0] + dr) * n + (i0[:, 1] + dg)) * n + (i0[:, 2] + db)
                wsum += np.bincount(flat, weights=w, minlength=n ** 3)
                for c in range(3):
                    acc[:, c] += np.bincount(flat, weights=w * dst[:, c], minlength=n ** 3)

    return acc.reshape(n, n, n, 3), wsum.reshape(n, n, n)


def build(src, dst, n, smooth_passes, robust):
    acc, w = splat(src, dst, n)
    known = w > 1e-6
    vals = np.zeros_like(acc, dtype=np.float32)
    vals[known] = (acc[known] / w[known][..., None]).astype(np.float32)
    coverage = float(known.mean())

    if robust:
        lut0 = lutlib.smooth_grid(lutlib.fill_holes(vals, known), 1)
        pred = lutlib.apply_lut(src, lut0)
        resid = np.abs(pred - dst).max(axis=1)
        mad = np.median(np.abs(resid - np.median(resid))) + 1e-6
        thresh = np.median(resid) + 6.0 * 1.4826 * mad
        keep = resid <= thresh
        dropped = float(1.0 - keep.mean())
        print(f"  robust pass: dropped {dropped*100:.2f}% of samples "
              f"(residual > {thresh*255:.1f}/255)")
        acc, w = splat(src[keep], dst[keep], n)
        known = w > 1e-6
        vals = np.zeros_like(acc, dtype=np.float32)
        vals[known] = (acc[known] / w[known][..., None]).astype(np.float32)
        coverage = float(known.mean())

    filled = lutlib.fill_holes(vals, known)

    # Smooth mainly where we have little or no evidence; trust dense cells.
    sm = lutlib.smooth_grid(filled, smooth_passes) if smooth_passes else filled
    wref = np.median(w[known]) if known.any() else 1.0
    conf = np.clip(w / max(wref, 1e-9), 0.0, 1.0).astype(np.float32)
    alpha = np.where(known, 1.0 - 0.85 * conf, 1.0).astype(np.float32)[..., None]
    lut = np.clip(filled * (1.0 - alpha) + sm * alpha, 0.0, 1.0).astype(np.float32)

    return lut, coverage


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--pair", nargs=2, action="append", metavar=("OFF", "ON"),
                    required=True, help="one before/after pair; repeatable")
    ap.add_argument("--out", required=True, help="output .cube path")
    ap.add_argument("--title", default="Fitted look")
    ap.add_argument("--size", type=int, default=33, help="LUT cube size (default 33)")
    ap.add_argument("--max-samples", type=int, default=8_000_000)
    ap.add_argument("--smooth", type=int, default=1, help="blur passes on the grid")
    ap.add_argument("--no-robust", action="store_true", help="skip outlier rejection")
    ap.add_argument("--seed", type=int, default=0)
    args = ap.parse_args()

    print("Loading pairs:")
    src, dst = load_pairs(args.pair, args.max_samples, args.seed)
    print(f"  {len(src)/1e6:.2f} M samples total\n")

    lut, coverage = build(src, dst, args.size, args.smooth, not args.no_robust)

    # Self-check on the fitting data (optimistic by construction -- validate.py
    # is what tells you whether the look is really a global transform).
    pred = lutlib.apply_lut(src, lut)
    de = lutlib.delta_e_srgb(pred, dst)
    print(f"\n  cube coverage: {coverage*100:.1f}% of {args.size}^3 cells measured")
    print(f"  fit residual (training data): dE00 mean {de.mean():.3f}  "
          f"p95 {np.percentile(de, 95):.3f}  max {de.max():.3f}")

    # How far the look moves the image at all -- context for the residual above.
    de_id = lutlib.delta_e_srgb(src, dst)
    print(f"  look strength: dE00 mean {de_id.mean():.2f}  p95 {np.percentile(de_id, 95):.2f}")

    os.makedirs(os.path.dirname(os.path.abspath(args.out)) or ".", exist_ok=True)
    lutlib.write_cube(args.out, lut, title=args.title)
    print(f"\n  wrote {args.out}")


if __name__ == "__main__":
    main()
