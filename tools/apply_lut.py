"""Apply a fitted LUT to any image, with the same controls the iOS app will expose.

    intensity : linear blend between the original and the look (LUX's 0-100% slider)
    grain     : monochrome grain, strongest in the midtones (LUX defaults it to 0)

Usage:
    python apply_lut.py --lut ../luts/eternal.cube --intensity 0.6 --grain 0.15 photo.jpg
"""

import argparse
import os

import numpy as np
from PIL import Image

import lutlib

Image.MAX_IMAGE_PIXELS = None


def add_grain(img, amount, seed=0):
    """Luminance-weighted monochrome grain: peaks at mid grey, fades at both ends."""
    if amount <= 0:
        return img
    rng = np.random.default_rng(seed)
    lum = img @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
    weight = (4.0 * lum * (1.0 - lum)) ** 0.5  # 0 at black/white, 1 at mid grey
    noise = rng.normal(0.0, 1.0, size=lum.shape).astype(np.float32)
    return np.clip(img + (noise * weight * amount * 0.06)[..., None], 0.0, 1.0)


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("images", nargs="+")
    ap.add_argument("--lut", required=True)
    ap.add_argument("--intensity", type=float, default=1.0, help="0.0 - 1.0")
    ap.add_argument("--grain", type=float, default=0.0, help="0.0 - 1.0")
    ap.add_argument("--suffix", default=None, help="default: _<lut name>")
    ap.add_argument("--out-dir", default=None)
    ap.add_argument("--quality", type=int, default=95)
    args = ap.parse_args()

    lut = lutlib.read_cube(args.lut)
    name = os.path.splitext(os.path.basename(args.lut))[0]
    suffix = args.suffix if args.suffix is not None else f"_{name}"
    alpha = float(np.clip(args.intensity, 0.0, 1.0))

    for path in args.images:
        img = Image.open(path)
        exif = img.info.get("exif")
        icc = img.info.get("icc_profile")
        if img.mode != "RGB":
            img = img.convert("RGB")
        arr = np.asarray(img, dtype=np.float32) / 255.0

        out = lutlib.apply_lut(arr, lut)
        if alpha < 1.0:
            out = arr * (1.0 - alpha) + out * alpha
        out = add_grain(out, args.grain)

        stem, ext = os.path.splitext(os.path.basename(path))
        dest_dir = args.out_dir or os.path.dirname(os.path.abspath(path))
        os.makedirs(dest_dir, exist_ok=True)
        dest = os.path.join(dest_dir, f"{stem}{suffix}{ext or '.jpg'}")

        result = Image.fromarray((np.clip(out, 0, 1) * 255 + 0.5).astype(np.uint8), mode="RGB")
        save_kwargs = {"quality": args.quality, "subsampling": 0}
        if ext.lower() in (".png", ".tif", ".tiff"):
            save_kwargs = {}
        if exif:
            save_kwargs["exif"] = exif
        if icc:
            save_kwargs["icc_profile"] = icc
        result.save(dest, **save_kwargs)
        print(f"  {os.path.basename(path)} -> {os.path.basename(dest)}"
              f"  (intensity {alpha:.2f}, grain {args.grain:.2f})")


if __name__ == "__main__":
    main()
