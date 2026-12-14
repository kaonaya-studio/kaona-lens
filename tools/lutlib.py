"""Shared helpers: sRGB/Lab conversions, deltaE2000, .cube I/O, LUT application."""

import numpy as np

# ---------------------------------------------------------------- color spaces

def srgb_to_linear(c):
    c = np.asarray(c, dtype=np.float64)
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def linear_to_srgb(c):
    c = np.asarray(c, dtype=np.float64)
    return np.where(c <= 0.0031308, c * 12.92, 1.055 * np.clip(c, 0, None) ** (1 / 2.4) - 0.055)


# sRGB primaries, D65 white point
_M_RGB2XYZ = np.array([
    [0.4124564, 0.3575761, 0.1804375],
    [0.2126729, 0.7151522, 0.0721750],
    [0.0193339, 0.1191920, 0.9503041],
])
_WHITE_D65 = np.array([0.95047, 1.00000, 1.08883])


def srgb_to_lab(rgb):
    """rgb: (..., 3) float in [0, 1], gamma-encoded sRGB -> CIELab (D65)."""
    lin = srgb_to_linear(np.clip(rgb, 0.0, 1.0))
    xyz = lin @ _M_RGB2XYZ.T
    t = xyz / _WHITE_D65
    eps = 216 / 24389
    kappa = 24389 / 27
    f = np.where(t > eps, np.cbrt(t), (kappa * t + 16) / 116)
    L = 116 * f[..., 1] - 16
    a = 500 * (f[..., 0] - f[..., 1])
    b = 200 * (f[..., 1] - f[..., 2])
    return np.stack([L, a, b], axis=-1)


def delta_e_2000(lab1, lab2):
    """CIEDE2000 between two (..., 3) Lab arrays. kL = kC = kH = 1."""
    L1, a1, b1 = lab1[..., 0], lab1[..., 1], lab1[..., 2]
    L2, a2, b2 = lab2[..., 0], lab2[..., 1], lab2[..., 2]

    C1 = np.hypot(a1, b1)
    C2 = np.hypot(a2, b2)
    Cbar = 0.5 * (C1 + C2)
    G = 0.5 * (1 - np.sqrt(Cbar ** 7 / (Cbar ** 7 + 25.0 ** 7 + 1e-30)))
    ap1, ap2 = (1 + G) * a1, (1 + G) * a2
    Cp1, Cp2 = np.hypot(ap1, b1), np.hypot(ap2, b2)

    hp1 = np.degrees(np.arctan2(b1, ap1)) % 360
    hp2 = np.degrees(np.arctan2(b2, ap2)) % 360

    dLp = L2 - L1
    dCp = Cp2 - Cp1
    CpProd = Cp1 * Cp2
    dhp = hp2 - hp1
    dhp = np.where(dhp > 180, dhp - 360, dhp)
    dhp = np.where(dhp < -180, dhp + 360, dhp)
    dhp = np.where(CpProd == 0, 0.0, dhp)
    dHp = 2 * np.sqrt(CpProd) * np.sin(np.radians(dhp / 2))

    Lpbar = 0.5 * (L1 + L2)
    Cpbar = 0.5 * (Cp1 + Cp2)
    hsum = hp1 + hp2
    hdiff = np.abs(hp1 - hp2)
    hpbar = np.where(
        CpProd == 0, hsum,
        np.where(hdiff <= 180, 0.5 * hsum,
                 np.where(hsum < 360, 0.5 * (hsum + 360), 0.5 * (hsum - 360))),
    )

    T = (1
         - 0.17 * np.cos(np.radians(hpbar - 30))
         + 0.24 * np.cos(np.radians(2 * hpbar))
         + 0.32 * np.cos(np.radians(3 * hpbar + 6))
         - 0.20 * np.cos(np.radians(4 * hpbar - 63)))

    dTheta = 30 * np.exp(-(((hpbar - 275) / 25) ** 2))
    RC = 2 * np.sqrt(Cpbar ** 7 / (Cpbar ** 7 + 25.0 ** 7 + 1e-30))
    SL = 1 + (0.015 * (Lpbar - 50) ** 2) / np.sqrt(20 + (Lpbar - 50) ** 2)
    SC = 1 + 0.045 * Cpbar
    SH = 1 + 0.015 * Cpbar * T
    RT = -np.sin(np.radians(2 * dTheta)) * RC

    return np.sqrt(
        (dLp / SL) ** 2 + (dCp / SC) ** 2 + (dHp / SH) ** 2
        + RT * (dCp / SC) * (dHp / SH)
    )


def delta_e_srgb(a, b):
    """Convenience: CIEDE2000 between two gamma-encoded sRGB arrays in [0, 1]."""
    return delta_e_2000(srgb_to_lab(a), srgb_to_lab(b))


# ------------------------------------------------------------------- .cube I/O

def write_cube(path, lut, title="LUT", domain=(0.0, 1.0)):
    """lut: (N, N, N, 3) indexed [r, g, b]. .cube stores red varying fastest."""
    n = lut.shape[0]
    flat = np.clip(lut, 0.0, 1.0).transpose(2, 1, 0, 3).reshape(-1, 3)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(f'TITLE "{title}"\n')
        f.write(f"LUT_3D_SIZE {n}\n")
        f.write(f"DOMAIN_MIN {domain[0]:.6f} {domain[0]:.6f} {domain[0]:.6f}\n")
        f.write(f"DOMAIN_MAX {domain[1]:.6f} {domain[1]:.6f} {domain[1]:.6f}\n")
        for r, g, b in flat:
            f.write(f"{r:.6f} {g:.6f} {b:.6f}\n")


def read_cube(path):
    """Returns (N, N, N, 3) array indexed [r, g, b]."""
    n = None
    values = []
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            head = line.split()[0].upper()
            if head == "LUT_3D_SIZE":
                n = int(line.split()[1])
                continue
            if head in ("TITLE", "DOMAIN_MIN", "DOMAIN_MAX", "LUT_1D_SIZE"):
                continue
            parts = line.split()
            if len(parts) == 3:
                try:
                    values.append([float(p) for p in parts])
                except ValueError:
                    continue
    if n is None:
        raise ValueError(f"{path}: no LUT_3D_SIZE found")
    arr = np.asarray(values, dtype=np.float32)
    if arr.shape[0] != n ** 3:
        raise ValueError(f"{path}: expected {n**3} entries, got {arr.shape[0]}")
    return arr.reshape(n, n, n, 3).transpose(2, 1, 0, 3).copy()


def identity_lut(n):
    ramp = np.linspace(0.0, 1.0, n, dtype=np.float32)
    r, g, b = np.meshgrid(ramp, ramp, ramp, indexing="ij")
    return np.stack([r, g, b], axis=-1)


# ------------------------------------------------------------- LUT application

def apply_lut(img, lut):
    """Trilinear 3D LUT. img: (..., 3) float in [0, 1]. Returns same shape."""
    n = lut.shape[0]
    g = np.clip(img, 0.0, 1.0).astype(np.float32) * (n - 1)
    i0 = np.minimum(np.floor(g).astype(np.int32), n - 2)
    f = g - i0
    ir, ig, ib = i0[..., 0], i0[..., 1], i0[..., 2]
    fr, fg, fb = f[..., 0], f[..., 1], f[..., 2]

    out = np.zeros(img.shape[:-1] + (3,), dtype=np.float32)
    for dr in (0, 1):
        wr = fr if dr else 1.0 - fr
        for dg in (0, 1):
            wg = fg if dg else 1.0 - fg
            for db in (0, 1):
                wb = fb if db else 1.0 - fb
                w = (wr * wg * wb)[..., None]
                out += w * lut[ir + dr, ig + dg, ib + db]
    return out


# -------------------------------------------------------------- grid utilities

def shift(a, axis, step):
    """Shift along `axis` with edge replication (no wrap-around)."""
    pad = [(0, 0)] * a.ndim
    pad[axis] = (1, 1)
    ap = np.pad(a, pad, mode="edge")
    sl = [slice(None)] * a.ndim
    sl[axis] = slice(1 + step, 1 + step + a.shape[axis])
    return ap[tuple(sl)]


def fill_holes(vals, known):
    """Propagate known cells into unknown ones by 6-neighbour averaging."""
    cur = vals.copy()
    k = known.copy()
    while not k.all():
        acc = np.zeros_like(cur)
        cnt = np.zeros(k.shape, dtype=np.float32)
        masked = np.where(k[..., None], cur, 0.0)
        kf = k.astype(np.float32)
        for axis in range(3):
            for step in (-1, 1):
                acc += shift(masked, axis, step)
                cnt += shift(kf, axis, step)
        newly = (~k) & (cnt > 0)
        if not newly.any():
            break
        cur[newly] = acc[newly] / cnt[newly][..., None]
        k |= newly
    return cur


def smooth_grid(vals, passes=1):
    """Separable [1, 2, 1] blur over the 3D grid, edge-replicated."""
    cur = vals.astype(np.float32)
    for _ in range(passes):
        for axis in range(3):
            cur = (shift(cur, axis, -1) + 2.0 * cur + shift(cur, axis, 1)) / 4.0
    return cur
