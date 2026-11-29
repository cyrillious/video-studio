"""Generate S-Log3 / S-Gamut3.Cine -> Rec.709 creative mountain LUTs (.cube).

Input domain: ffmpeg RGB after standard limited->full decode (0..1 = code 64..940).
We undo that to recover Sony code values before decoding S-Log3.
"""
import sys
import numpy as np

N = 65

# ---------- colour science ----------
def slog3_to_lin(cv):
    c = cv * 1023.0
    hi = (10.0 ** ((c - 420.0) / 261.5)) * 0.19 - 0.01
    lo = (c - 95.0) * 0.01125 / (171.2102946929 - 95.0)
    return np.where(c >= 171.2102946929, hi, lo)

def rgb_to_xyz(prims, white=(0.3127, 0.3290)):
    xy = np.array(prims)
    xyz = np.stack([xy[:, 0] / xy[:, 1], np.ones(3), (1 - xy[:, 0] - xy[:, 1]) / xy[:, 1]])
    wx, wy = white
    W = np.array([wx / wy, 1.0, (1 - wx - wy) / wy])
    S = np.linalg.solve(xyz, W)
    return xyz * S

SG3C = rgb_to_xyz([(0.766, 0.275), (0.225, 0.800), (0.089, -0.087)])
R709 = rgb_to_xyz([(0.64, 0.33), (0.30, 0.60), (0.15, 0.06)])
M = np.linalg.inv(R709) @ SG3C  # S-Gamut3.Cine -> Rec.709 linear

KR, KB = 0.2126, 0.0722
def luma(v):
    return KR * v[..., 0] + (1 - KR - KB) * v[..., 1] + KB * v[..., 2]

def to_ycc(v):
    y = luma(v)
    cb = (v[..., 2] - y) / (2 * (1 - KB))
    cr = (v[..., 0] - y) / (2 * (1 - KR))
    return y, cb, cr

def from_ycc(y, cb, cr):
    r = y + 2 * (1 - KR) * cr
    b = y + 2 * (1 - KB) * cb
    g = (y - KR * r - KB * b) / (1 - KR - KB)
    return np.stack([r, g, b], -1)

def hue_of(rgb):
    _, cb, cr = to_ycc(np.array(rgb, float))
    return np.degrees(np.arctan2(cr, cb))

def hue_weight(h, center, width):
    d = (h - center + 180) % 360 - 180
    return np.exp(-0.5 * (d / width) ** 2)

def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)

# ---------- tone ----------
def tonemap(x, contrast, mid_out=0.13, white=1.02):
    """Log-logistic filmic curve, per channel. scene-linear -> display-linear."""
    x = np.maximum(x, 0)
    c = contrast
    # y = white * x^c / (x^c + k), solve k so 0.18 -> mid_out
    k = (0.18 ** c) * (white / mid_out - 1)
    xc = x ** c
    return white * xc / (xc + k)

# ---------- looks ----------
LOOKS = {
    # Golden evening light, warm highlights, teal-leaning shadows, grass to gold-olive
    "Alpenglow": dict(
        exposure=0.15, wb=(1.06, 1.0, 0.90), contrast=1.45, mid=0.135,
        sat=1.12, sat_shadow=0.85, sat_high=0.9,
        greens=dict(shift=-9, sat=0.82), sky=dict(shift=6, sat=1.15), skin=dict(shift=0, sat=1.05),
        shadow_tint=(-0.012, 0.004, 0.016), high_tint=(0.03, 0.012, -0.03),
        lift=0.025, gain=0.98, curve=0.10,
    ),
    # Moody, desaturated Nordic look: olive/teal greens, cool shadows, matte blacks
    "Nordic_Moody": dict(
        exposure=-0.02, wb=(0.97, 1.0, 1.04), contrast=1.35, mid=0.12,
        sat=0.78, sat_shadow=0.7, sat_high=0.75,
        greens=dict(shift=16, sat=0.72), sky=dict(shift=-4, sat=0.85), skin=dict(shift=4, sat=0.95),
        shadow_tint=(-0.01, 0.008, 0.02), high_tint=(0.006, 0.004, -0.004),
        lift=0.055, gain=0.94, curve=0.14,
    ),
    # Soft warm film stock: creamy highlights, faded blacks, yellow-green foliage
    "Film_Summit": dict(
        exposure=0.1, wb=(1.03, 1.0, 0.95), contrast=1.3, mid=0.14,
        sat=0.95, sat_shadow=0.8, sat_high=0.82,
        greens=dict(shift=-6, sat=0.8), sky=dict(shift=10, sat=1.05), skin=dict(shift=-3, sat=1.08),
        shadow_tint=(0.004, 0.006, 0.014), high_tint=(0.022, 0.014, -0.014),
        lift=0.045, gain=0.96, curve=0.06,
    ),
    # Crisp, clean, punchy alpine: deep sky, vivid controlled greens
    "Clean_Alpine": dict(
        exposure=0.05, wb=(1.0, 1.0, 1.0), contrast=1.55, mid=0.13,
        sat=1.2, sat_shadow=0.95, sat_high=0.92,
        greens=dict(shift=10, sat=0.86), sky=dict(shift=-6, sat=1.25), skin=dict(shift=0, sat=1.0),
        shadow_tint=(-0.004, 0.0, 0.008), high_tint=(0.006, 0.004, -0.004),
        lift=0.012, gain=1.0, curve=0.12,
    ),
    # Reference: Dolomites travel look. Airy, soft contrast, faded shadows, cyan sky, olive-gold grass, creamy highlights
    "Dolomiti": dict(
        exposure=0.25, wb=(1.01, 1.0, 0.98), contrast=1.3, mid=0.155,
        sat=0.98, sat_shadow=0.8, sat_high=0.7,
        greens=dict(shift=-7, sat=0.8), sky=dict(shift=-10, sat=1.3), skin=dict(shift=0, sat=1.0),
        shadow_tint=(-0.004, 0.006, 0.012), high_tint=(0.014, 0.009, -0.008),
        lift=0.05, gain=0.975, curve=0.06,
    ),
    # Plain technical conversion, no creative look (good base / before-after)
    "Neutral_709": dict(
        exposure=0.0, wb=(1.0, 1.0, 1.0), contrast=1.4, mid=0.13,
        sat=1.0, sat_shadow=1.0, sat_high=1.0,
        greens=dict(shift=0, sat=1.0), sky=dict(shift=0, sat=1.0), skin=dict(shift=0, sat=1.0),
        shadow_tint=(0, 0, 0), high_tint=(0, 0, 0),
        lift=0.0, gain=1.0, curve=0.0,
    ),
}

H_GREEN = hue_of([0.35, 0.55, 0.15])   # grass
H_SKY = hue_of([0.35, 0.55, 0.85])     # sky blue
H_SKIN = hue_of([0.85, 0.6, 0.45])     # skin / warm


def grade(v, p):
    # v: ffmpeg full-range RGB (limited-decoded). Recover Sony code values.
    cv = (v * 876.0 + 64.0) / 1023.0
    lin = slog3_to_lin(cv)
    lin = lin @ M.T
    lin = lin * (2.0 ** p["exposure"]) * np.array(p["wb"])
    disp = tonemap(lin, p["contrast"], p["mid"])
    e = np.clip(disp, 0, None) ** (1 / 2.4)

    # S-curve around mid in encoded space
    a = p["curve"]
    e = e + a * (e - 0.45) * (1 - np.abs(2 * np.clip(e, 0, 1) - 1)) * 0.5 * np.sign(1)

    y, cb, cr = to_ycc(e)
    h = np.degrees(np.arctan2(cr, cb))
    chroma = np.hypot(cb, cr)
    # hue-specific rotation + saturation
    rot = np.zeros_like(h)
    satm = np.ones_like(h)
    for key, center, width in (("greens", H_GREEN, 28), ("sky", H_SKY, 26), ("skin", H_SKIN, 22)):
        w = hue_weight(h, center, width) * smoothstep(0.0, 0.03, chroma)
        rot += w * p[key]["shift"]
        satm *= 1 + w * (p[key]["sat"] - 1)
    ang = np.radians(h + rot)
    # luma-dependent global saturation
    s_lum = np.interp(y, [0.0, 0.25, 0.6, 1.0], [p["sat_shadow"], 1.0, 1.0, p["sat_high"]])
    chroma = chroma * satm * s_lum * p["sat"]
    cb, cr = chroma * np.cos(ang), chroma * np.sin(ang)
    e = from_ycc(y, cb, cr)

    # split tone
    yy = np.clip(luma(e), 0, 1)[..., None]
    sh = (1 - smoothstep(0.0, 0.5, yy))
    hi = smoothstep(0.45, 1.0, yy)
    e = e + sh * np.array(p["shadow_tint"]) + hi * np.array(p["high_tint"])

    # fade / gain
    e = p["lift"] + e * (p["gain"] - p["lift"])
    # soft highlight shoulder to avoid hard clip
    e = np.where(e > 0.9, 0.9 + 0.1 * np.tanh((e - 0.9) / 0.1), e)
    return np.clip(e, 0, 1)


def write_cube(path, title, p):
    g = np.linspace(0, 1, N)
    # .cube order: R fastest, then G, then B
    b, gg, r = np.meshgrid(g, g, g, indexing="ij")
    v = np.stack([r, gg, b], -1).reshape(-1, 3)
    out = grade(v, p)
    with open(path, "w") as f:
        f.write(f'TITLE "{title}"\n')
        f.write("# Input: Sony S-Log3 / S-Gamut3.Cine (video levels). Output: Rec.709 gamma 2.4\n")
        f.write(f"LUT_3D_SIZE {N}\nDOMAIN_MIN 0.0 0.0 0.0\nDOMAIN_MAX 1.0 1.0 1.0\n")
        np.savetxt(f, out, fmt="%.6f")


if __name__ == "__main__":
    outdir = sys.argv[1]
    for name, p in LOOKS.items():
        write_cube(f"{outdir}/FX30_SLog3_{name}.cube", name, p)
        print("wrote", name)
