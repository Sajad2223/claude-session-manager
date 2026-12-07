#!/usr/bin/env python3
"""Generate AppIcon.icns for Claude AutoContinue — a native-style macOS squircle.

Design: a warm Claude-coral squircle (superellipse) with a soft drop shadow, and a
white "resume" glyph — a play triangle inside a circular-arrow ring (auto-continue /
resume-on-a-cycle). Rendered supersampled with Pillow, then downscaled for crisp edges.
No external assets or SVG renderer needed.
"""
import math
from PIL import Image, ImageDraw, ImageFilter

try:
    import numpy as np
    HAVE_NUMPY = True
except Exception:
    HAVE_NUMPY = False

FINAL = 1024
SS = 3                      # supersample factor
S = FINAL * SS

# macOS icons leave a margin around the squircle (~the standard icon grid).
MARGIN = int(S * 0.092)
L, T = MARGIN, MARGIN
R = S - MARGIN
A = (R - L) / 2.0
CX = CY = (L + R) / 2.0
N = 5.0                     # superellipse exponent → Apple-like continuous corners

# Claude-coral diagonal gradient (top-left lighter → bottom-right deeper terracotta).
TOP = (228, 137, 104)      # #E48968
BOT = (185, 86, 54)        # #B95636


def squircle_alpha():
    """Return an L-mode image: 255 inside the squircle, anti-aliased at the edge."""
    if HAVE_NUMPY:
        yy, xx = np.mgrid[0:S, 0:S].astype(np.float64)
        d = (np.abs((xx - CX) / A) ** N) + (np.abs((yy - CY) / A) ** N)
        # Soft edge: convert the implicit distance to a ~1px-wide alpha ramp.
        edge = 1.5 * SS
        # gradient magnitude of d near boundary ≈ N/A; map (1 - d) to pixels.
        alpha = np.clip((1.0 - d) * (A / N) / edge + 0.5, 0.0, 1.0)
        return Image.fromarray((alpha * 255).astype("uint8"), mode="L")
    # Fallback: rounded rectangle (circular corners).
    m = Image.new("L", (S, S), 0)
    ImageDraw.Draw(m).rounded_rectangle([L, T, R, R], radius=int(A * 0.62), fill=255)
    return m


def gradient_rgb():
    if HAVE_NUMPY:
        yy, xx = np.mgrid[0:S, 0:S].astype(np.float64)
        t = np.clip((xx + yy) / (2.0 * S), 0.0, 1.0)
        img = np.zeros((S, S, 3), dtype="uint8")
        for i in range(3):
            img[:, :, i] = (TOP[i] * (1 - t) + BOT[i] * t).astype("uint8")
        return Image.fromarray(img, mode="RGB")
    base = Image.new("RGB", (S, S), TOP)
    px = base.load()
    for y in range(S):
        for x in range(0, S, 1):
            t = (x + y) / (2.0 * S)
            px[x, y] = tuple(int(TOP[i] * (1 - t) + BOT[i] * t) for i in range(3))
    return base


def draw_glyph(canvas):
    d = ImageDraw.Draw(canvas)
    cx, cy = CX, CY - S * 0.005          # optical centering
    white = (255, 255, 255, 255)

    # --- circular-arrow ring (resume / loop), with a gap at the top ---
    ring_r = S * 0.300
    ring_w = int(S * 0.052)
    bbox = [cx - ring_r, cy - ring_r, cx + ring_r, cy + ring_r]
    # PIL angles: 0°=East, 90°=South, 270°=North(top). Draw clockwise 300°→240°,
    # leaving a ~60° gap straddling the top for the arrowhead.
    d.arc(bbox, start=308, end=232, width=ring_w, fill=white)

    # Arrowhead at the start end (~308°), pointing in the clockwise tangent direction.
    th = math.radians(308)
    px = cx + ring_r * math.cos(th)
    py = cy + ring_r * math.sin(th)
    tang = (-math.sin(th), math.cos(th))     # clockwise tangent
    norm = (math.cos(th), math.sin(th))      # outward normal
    ln = S * 0.085
    hw = S * 0.075
    tip = (px + tang[0] * ln, py + tang[1] * ln)
    b1 = (px + norm[0] * hw, py + norm[1] * hw)
    b2 = (px - norm[0] * hw, py - norm[1] * hw)
    d.polygon([tip, b1, b2], fill=white)

    # --- play triangle in the centre ---
    pw = S * 0.150            # half-width-ish
    ph = S * 0.150
    off = S * 0.020          # nudge left so the triangle looks centred
    p_left = cx - pw * 0.75 - off
    p_right = cx + pw + 0.0 - off
    pts = [(p_left, cy - ph), (p_left, cy + ph), (p_right, cy)]
    d.polygon(pts, fill=white)


def main():
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    # Soft drop shadow under the squircle for a floating, native look.
    mask = squircle_alpha()
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    shadow.putalpha(mask.point(lambda a: int(a * 0.33)))
    shadow = shadow.filter(ImageFilter.GaussianBlur(S * 0.018))
    canvas.alpha_composite(shadow, (0, int(S * 0.012)))

    # The coloured squircle.
    grad = gradient_rgb().convert("RGBA")
    grad.putalpha(mask)
    canvas.alpha_composite(grad)

    # Glyph on top.
    draw_glyph(canvas)

    out = canvas.resize((FINAL, FINAL), Image.LANCZOS)
    out.save("icon_1024.png")
    print("wrote icon_1024.png")


if __name__ == "__main__":
    main()
