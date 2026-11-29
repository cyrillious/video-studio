"""Reference-based S-Log3 / S-Gamut3.Cine -> Rec.709 (gamma 2.4) looks, v2.

Built from the user's reference stills (Alpstein 35 mm film, cobalt sky, glacier pastel,
faded trail, warm Andes earth, night flash). Same input domain as make_luts.py:
0..1 = video-range decoded code values (64..940).

Hue angles are vectorscope angles atan2(Cr, Cb) in degrees:
red ~103, orange ~125, yellow ~167, grass ~175-185, green ~240, cyan ~283, sky ~300-320, blue ~347.
"""
import sys
import numpy as np
from make_luts import slog3_to_lin, M, to_ycc, from_ycc, luma, smoothstep, tonemap

N = 65


def hue_w(h, center, width):
    d = (h - center + 180) % 360 - 180
    return np.exp(-0.5 * (d / width) ** 2)


LOOKS = {
    # Sunny 35 mm colour negative on the Alpstein: lime-yellow grass, cyan-blue sky, creamy whites,
    # slightly teal shadows, dense saturated colours.
    "Alpstein_35mm": dict(
        exposure=0.2, wb=(0.99, 1.0, 1.0), contrast=1.55, mid=0.15, white=1.03,
        hues=[  # center, width, shift, sat, lum
            (180, 22, 3, 1.3, 1.02),     # grass: fresh green-lime, not neon
            (160, 16, 6, 0.9, 1.0),      # yellow cast in backlight -> calmer
            (222, 24, -6, 1.25, 0.96),   # deeper greens
            (312, 24, -9, 1.9, 0.9),     # sky -> cyan-blue, a touch darker
            (125, 16, 0, 1.05, 1.0),     # skin / warm
            (105, 16, 0, 1.15, 0.97),    # reds
        ],
        sat=0.98, sat_shadow=0.95, sat_high=0.7, density=0.22,
        shadow_tint=(-0.012, 0.004, 0.010), high_tint=(0.0, 0.002, 0.004),
        lift=0.035, gain=0.985, shoulder=0.9,
    ),
    # Overcast / soft light Säntis frames: airy, creamy, yellow-green meadows, gentle contrast.
    "Saentis_Soft": dict(
        exposure=0.3, wb=(1.0, 1.0, 0.99), contrast=1.35, mid=0.16, white=1.03,
        hues=[
            (180, 24, 2, 1.2, 1.05),
            (160, 16, 6, 0.9, 1.0),
            (222, 24, -8, 1.1, 1.0),
            (312, 26, -8, 1.25, 0.95),
            (125, 16, 0, 1.03, 1.0),
        ],
        sat=0.92, sat_shadow=0.85, sat_high=0.7, density=0.15,
        shadow_tint=(-0.008, 0.005, 0.004), high_tint=(0.004, 0.003, -0.004),
        lift=0.06, gain=0.975, shoulder=0.88,
    ),
    # Deep cobalt / navy sky, clean white snow, crisp contrast (polariser feel).
    "Cobalt_Summit": dict(
        exposure=0.1, wb=(0.99, 1.0, 1.01), contrast=1.7, mid=0.13, white=1.04,
        hues=[
            (312, 32, 6, 2.5, 0.68),     # sky -> saturated navy, darker
            (283, 22, 14, 1.6, 0.8),     # cyan -> blue
            (180, 24, -4, 1.2, 1.0),
            (125, 16, 0, 1.0, 1.0),
        ],
        sat=1.05, sat_shadow=1.0, sat_high=0.7, density=0.3,
        shadow_tint=(-0.004, 0.0, 0.010), high_tint=(-0.002, 0.0, 0.004),
        lift=0.005, gain=1.0, shoulder=0.92,
    ),
    # Ice-climbing pastel: milky lifted blacks, cyan highlights, warm yellows kept alive.
    "Glacier_Pastel": dict(
        exposure=0.35, wb=(0.95, 1.0, 1.06), contrast=1.1, mid=0.18, white=1.02,
        hues=[
            (150, 26, 0, 1.5, 1.05),     # yellow / orange jackets keep punch
            (185, 26, 22, 0.6, 1.05),    # greens -> mint, muted
            (225, 26, 18, 0.6, 1.05),
            (305, 30, -12, 0.85, 1.08),  # sky -> pastel cyan
        ],
        sat=0.75, sat_shadow=0.7, sat_high=0.7, density=0.0,
        shadow_tint=(-0.016, 0.004, 0.018), high_tint=(-0.040, 0.008, 0.028),
        lift=0.18, gain=0.97, shoulder=0.86,
    ),
    # Faded cinematic trail: matte teal blacks, low whites, olive-teal greens, muted colour.
    "Faded_Trail": dict(
        exposure=0.15, wb=(0.99, 1.0, 0.98), contrast=1.35, mid=0.13, white=1.0,
        hues=[
            (180, 26, 8, 0.85, 0.95),    # grass -> olive-teal
            (230, 26, 12, 0.8, 0.95),
            (312, 28, -16, 0.8, 1.0),    # sky -> teal
        ],
        sat=0.72, sat_shadow=0.75, sat_high=0.65, density=0.1,
        shadow_tint=(-0.022, 0.010, 0.006), high_tint=(-0.016, 0.010, -0.018),
        lift=0.09, gain=0.82, shoulder=0.75,
    ),
    # Warm earth: saturated red-orange rock, golden grass, warm highlights.
    "Andes_Warm": dict(
        exposure=0.15, wb=(1.04, 1.0, 0.93), contrast=1.45, mid=0.14, white=1.03,
        hues=[
            (115, 30, -4, 1.5, 0.93),    # red / orange rock -> redder
            (160, 20, -6, 1.05, 0.98),   # yellow
            (182, 24, -8, 0.9, 1.0),     # grass -> golden olive
            (312, 26, 0, 0.8, 1.0),      # sky calmer
        ],
        sat=1.05, sat_shadow=0.9, sat_high=0.85, density=0.25,
        shadow_tint=(0.008, -0.004, -0.004), high_tint=(0.018, 0.002, -0.022),
        lift=0.03, gain=0.985, shoulder=0.9,
    ),
    # Night flash editorial: crushed blacks, blue shadows, hot orange, neutral bright highlights.
    "Night_Flash": dict(
        exposure=-0.3, wb=(0.95, 1.0, 1.07), contrast=1.9, mid=0.10, white=1.04,
        hues=[
            (120, 26, 0, 1.8, 1.0),      # orange pops
            (315, 50, 0, 1.9, 0.78),     # blues deep
            (190, 30, 28, 0.45, 0.85),   # greens -> dark muted teal
            (225, 30, 20, 0.5, 0.85),
        ],
        sat=1.05, sat_shadow=1.2, sat_high=0.75, density=0.2,
        shadow_tint=(-0.040, -0.004, 0.065), high_tint=(-0.004, 0.0, 0.006),
        lift=-0.015, gain=1.0, shoulder=0.92,
    ),
}


def grade(v, p):
    cv = (v * 876.0 + 64.0) / 1023.0
    lin = slog3_to_lin(cv) @ M.T
    lin = lin * (2.0 ** p["exposure"]) * np.array(p["wb"])
    disp = tonemap(lin, p["contrast"], p["mid"], p["white"])
    e = np.clip(disp, 0, None) ** (1 / 2.4)

    y, cb, cr = to_ycc(e)
    h = np.degrees(np.arctan2(cr, cb))
    c = np.hypot(cb, cr)
    gate = smoothstep(0.0, 0.03, c)
    rot = np.zeros_like(h)
    satm = np.ones_like(h)
    lumm = np.ones_like(h)
    for center, width, shift, sat, lum in p["hues"]:
        w = hue_w(h, center, width) * gate
        rot += w * shift
        satm *= 1 + w * (sat - 1)
        lumm *= 1 + w * (lum - 1) * smoothstep(0.0, 0.08, c)
    s_lum = np.interp(y, [0.0, 0.25, 0.6, 1.0], [p["sat_shadow"], 1.0, 1.0, p["sat_high"]])
    c2 = c * satm * s_lum * p["sat"]
    y2 = y * lumm
    # film density: saturated colours print darker
    y2 = y2 - p["density"] * (c2 - c).clip(0) * 0.6 - p["density"] * c2 * 0.15
    ang = np.radians(h + rot)
    e = from_ycc(y2, c2 * np.cos(ang), c2 * np.sin(ang))

    yy = np.clip(luma(e), 0, 1)[..., None]
    sh = 1 - smoothstep(0.0, 0.5, yy)
    hi = smoothstep(0.45, 1.0, yy)
    e = e + sh * np.array(p["shadow_tint"]) + hi * np.array(p["high_tint"])

    e = p["lift"] + e * (p["gain"] - p["lift"])
    s = p["shoulder"]
    top = p["gain"]
    e = np.where(e > s * top, s * top + (top - s * top) * np.tanh((e - s * top) / max(1e-3, top - s * top)), e)
    return np.clip(e, 0, 1)


def write_cube(path, title, p):
    g = np.linspace(0, 1, N)
    b, gg, r = np.meshgrid(g, g, g, indexing="ij")
    v = np.stack([r, gg, b], -1).reshape(-1, 3)
    out = grade(v, p)
    with open(path, "w") as f:
        f.write(f'TITLE "{title}"\n')
        f.write("# Input: Sony S-Log3 / S-Gamut3.Cine (video levels). Output: Rec.709 gamma 2.4\n")
        f.write("# Clip Lab v2 reference looks\n")
        f.write(f"LUT_3D_SIZE {N}\nDOMAIN_MIN 0.0 0.0 0.0\nDOMAIN_MAX 1.0 1.0 1.0\n")
        np.savetxt(f, out, fmt="%.6f")


if __name__ == "__main__":
    outdir = sys.argv[1]
    only = sys.argv[2:]
    for name, p in LOOKS.items():
        if only and name not in only:
            continue
        write_cube(f"{outdir}/FX30_SLog3_{name}.cube", name.replace("_", " "), p)
        print("wrote", name)
