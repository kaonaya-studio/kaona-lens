"""End-to-end self test: can we recover a known colour transform from JPEG pairs?

Builds a synthetic "Eternal-like" ground truth transform (S-curve contrast +
saturation boost + magenta lift), simulates the whole capture/export round trip
(lens blur, sensor noise, JPEG compression), fits a LUT from the charts only,
then validates on a held-out synthetic scene.

If the reported dE00 here is small, the toolchain is sound and any large error on
real Leica LUX exports means something about the look itself, not about the code.

    python selftest.py
"""

import os
import subprocess
import sys

import numpy as np
from PIL import Image, ImageFilter

import lutlib

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.path.join(HERE, "_selftest")


def ground_truth(rgb):
    """A plausible Eternal-ish look: strong S-curve, +saturation, magenta shadows."""
    x = np.clip(rgb, 0.0, 1.0)
    # Filmic S-curve on each channel.
    s = x * x * (3.0 - 2.0 * x)
    s = 0.25 * x + 0.75 * s
    # Saturation boost around luma.
    lum = s @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
    s = lum[..., None] + (s - lum[..., None]) * 1.28
    # Magenta lift, weighted toward the shadows.
    shadow = np.clip(1.0 - lum, 0.0, 1.0)[..., None] ** 2
    s = s + shadow * np.array([0.035, -0.012, 0.028], dtype=np.float32)
    # Slight highlight roll-off.
    s = np.where(s > 0.85, 0.85 + (s - 0.85) * 0.75, s)
    return np.clip(s, 0.0, 1.0)


def simulate_capture(chart, seed):
    """Chart on a screen -> photograph: blur, gain, noise. Returns float image."""
    rng = np.random.default_rng(seed)
    img = Image.fromarray((chart * 255 + 0.5).astype(np.uint8))
    img = img.filter(ImageFilter.GaussianBlur(1.4))
    arr = np.asarray(img, dtype=np.float32) / 255.0
    arr = np.clip(arr * 0.93 + 0.012, 0.0, 1.0)          # screen not full range
    arr = np.clip(arr + rng.normal(0, 0.0035, arr.shape).astype(np.float32), 0, 1)
    return arr


def save_jpeg(arr, path, quality=96):
    Image.fromarray((np.clip(arr, 0, 1) * 255 + 0.5).astype(np.uint8), mode="RGB").save(
        path, quality=quality, subsampling=0)


def synth_scene(w, h, seed):
    """Smooth random colour field standing in for a real photograph."""
    rng = np.random.default_rng(seed)
    small = rng.random((12, 16, 3)).astype(np.float32)
    img = Image.fromarray((small * 255).astype(np.uint8)).resize((w, h), Image.BICUBIC)
    img = img.filter(ImageFilter.GaussianBlur(6))
    arr = np.asarray(img, dtype=np.float32) / 255.0
    y = np.linspace(0.35, 1.0, h, dtype=np.float32)[:, None, None]
    return np.clip(arr * y, 0.0, 1.0)


def run(cmd):
    print("\n$ " + " ".join(cmd[1:]))
    r = subprocess.run(cmd, cwd=HERE, capture_output=True, text=True)
    print(r.stdout.rstrip())
    if r.returncode != 0:
        print(r.stderr, file=sys.stderr)
        raise SystemExit(f"step failed: {' '.join(cmd)}")
    return r.stdout


def main():
    os.makedirs(WORK, exist_ok=True)
    py = sys.executable

    # 1. charts (smaller than 4K to keep the test fast)
    run([py, "make_chart.py", "--out", WORK, "--width", "1920", "--height", "1080",
         "--cube-size", "18"])

    # 2. simulate the four exports (2 charts x off/on)
    print("\nSimulating captures and exports...")
    for i, chart_name in enumerate(("chart_cube", "chart_ramps")):
        chart = np.asarray(Image.open(os.path.join(WORK, chart_name + ".png")),
                           dtype=np.float32) / 255.0
        off = simulate_capture(chart, seed=100 + i)
        save_jpeg(off, os.path.join(WORK, f"off_{chart_name}.jpg"))
        save_jpeg(ground_truth(off), os.path.join(WORK, f"on_{chart_name}.jpg"))
        print(f"  off_{chart_name}.jpg / on_{chart_name}.jpg")

    # 3. held-out scene
    scene = synth_scene(1280, 854, seed=7)
    save_jpeg(scene, os.path.join(WORK, "off_scene.jpg"))
    save_jpeg(ground_truth(scene), os.path.join(WORK, "on_scene.jpg"))
    print("  off_scene.jpg / on_scene.jpg  (held out)")

    # 4. fit
    lut_path = os.path.join(WORK, "eternal_sim.cube")
    run([py, "fit_lut.py",
         "--pair", os.path.join(WORK, "off_chart_cube.jpg"), os.path.join(WORK, "on_chart_cube.jpg"),
         "--pair", os.path.join(WORK, "off_chart_ramps.jpg"), os.path.join(WORK, "on_chart_ramps.jpg"),
         "--out", lut_path, "--title", "Eternal sim"])

    # 5. validate on the held-out scene
    out = run([py, "validate_lut.py", "--lut", lut_path,
               "--off", os.path.join(WORK, "off_scene.jpg"),
               "--on", os.path.join(WORK, "on_scene.jpg"),
               "--report-dir", WORK])

    # 6. LUT-vs-LUT check against the exact ground truth on a dense grid
    grid = lutlib.identity_lut(65).reshape(-1, 3)
    de = lutlib.delta_e_srgb(lutlib.apply_lut(grid, lutlib.read_cube(lut_path)),
                             ground_truth(grid))
    print(f"\nWhole-cube accuracy vs ground truth (65^3 probes):")
    print(f"  dE00 mean {de.mean():.3f}  p95 {np.percentile(de, 95):.3f}  max {de.max():.3f}")
    print("  (the max lives in cube corners no chart pixel ever reached -- expected)")
    print(f"\nArtefacts in {WORK}")


if __name__ == "__main__":
    main()
