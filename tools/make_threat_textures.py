"""Threat indicator textures for DrievsEssentials_Nameplates.

Draws the art for three threat styles, fitted to a reference mock-up
(profiles least-squares fitted per edge, see the numbers below):

  * Warning    - thin orange-yellow outline hugging the plate, 45-degree
                 chamfered corners, soft halo; strong along the top and bottom
                 and near the corners, softer down the middle of the sides.
                 Variants bend the corners out round a target indicator's pins.
  * Overaggro  - red lines over the top and bottom edges, brightest mid-plate,
                 with a red accent bar standing off each end.
  * Meter      - orange glow domed over the top edge, a hot line along it.

Every file is WHITE with the light in its alpha channel, drawn with ADD blend
and tinted with SetVertexColor. Each style has two files: the halo (tinted
with the style's glow colour) and a thin "Core" (tinted with its highlight
colour) - a light core over a saturated halo is what makes the hot centre.

Overaggro is a nine-slice atlas: four corners at a fixed size, top/bottom
bands that stretch across the plate's width (their profile along the edge is
stored over the full width) and sides that stretch over its height. Warning
is an atlas of corner cells only, see warning_atlas(); WarningJoined is the
same atlas with the sides carried through as full strokes between the pins.
Both come once per pin head the corners can wrap (WARN_HEADS): Silver's in
ThreatWarning*.tga, Pins' in ThreatWarningPins*.tga. Each warning atlas also
has a third file, *NoGlow.tga: its halo cut to a thin rim round the line, for
the look with its glow turned off.

All geometry is in REFERENCE pixels: the mock-up's plate is 67px tall at its
frame (health bar 57px); the engine scales by (bar height / 57). Distances are
outward from the frame's outer edge.

Usage: python make_threat_textures.py <output dir>
"""
import os
import sys

import numpy as np

SPILL = 1.5          # light falling back inward from a stroke (hidden by the frame)
REF_FRAME_H = 67.0   # frame height the side profiles are authored against


# ── Fitted edge profiles ────────────────────────────────────────────────────
# o: stroke centre out from the frame edge; sig/k: stroke width and strength
# (core layer); halo = a*exp(-(t/lam)^p) + b*exp(-t/lam2), t out from the stroke.
WARN_TOP = dict(o=5.73, sig=0.83, k=0.454, a=0.110, lam=2.52, p=2.91, b=0.365, lam2=17.4)
WARN_BOT = dict(o=4.91, sig=0.84, k=0.660, a=0.227, lam=8.53, p=1.69, b=0.207, lam2=16.4)
WARN_SIDE_O = 5.4    # side strokes, joining both corners
WARN_CHAMF = 5.5     # corner cut along each leg
WARN_C = 52.0        # corner size
# The glow's reach, px out from the stroke (glow_reach): unchanged up to
# GLOW_T0, gone by GLOW_T1, which keeps it clear of the cell's edge even round
# the widest wrap (its stroke 18 px out). Overaggro's lines and accent bars
# (out from the bar's outer face, 15 px out) ease out the same way. NOGLOW:
# the 1/e width of the rim left round the stroke with the glow turned off.
GLOW_T0, GLOW_T1 = 8.0, 30.0
NOGLOW = 2.5

# Red edges: a narrow red line (a, lam) and a broad halo b1*exp(-t/l1) + b2*exp(-t/l2).
RED_TOP = dict(o=4.64, sig=0.50, k=0.346, a=0.117, lam=2.00, b1=0.048, l1=1.55, b2=0.393, l2=14.52)
RED_BOT = dict(o=4.90, sig=0.76, k=0.171, a=0.227, lam=2.38, b1=0.017, l1=1.42, b2=0.211, l2=10.55)
RED_C = 48.0
# Side accent bar: centre out from the frame, half width, span down the frame.
BAR_C, BAR_HALF, BAR_Y0, BAR_Y1, BAR_TAPER = 12.5, 2.4, 8.0, 62.0, 4.0
BAR_BODY, BAR_CORE = 0.35, 0.37
# Its halo is the bar as a line light: K(r) = w1*exp(-r/l1) + w2*exp(-(r/l2)^2).
BAR_K = (0.0145, 14.18, 0.0058, 9.15)

METER = dict(o=4.96, sig=0.88, k=0.446, a=0.677, lam=14.96, p=1.48, b=0.076, lam2=42.4)
# Across the plate, with k = 1 - u^2: halo amplitude k^ALPHA, its reach k^BETA,
# the hot line k^GAMMA.
METER_ALPHA, METER_BETA, METER_GAMMA = 0.583, 0.372, 1.569
METER_C = 48.0


# ── Helpers ─────────────────────────────────────────────────────────────────
def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def gauss(t, s):
    return np.exp(-0.5 * (t / s) ** 2)


def halo(P, t):
    """Halo at t px out from the stroke; inside it, a short spill."""
    tt = np.maximum(t, 0.0)
    h = P["a"] * np.exp(-(tt / P["lam"]) ** P.get("p", 3.0)) + P["b"] * np.exp(-tt / P["lam2"])
    return np.where(t >= 0, h, (P["a"] + P["b"]) * np.exp(np.minimum(t, 0.0) / SPILL))


def outer_fade(dist, size):
    return 1.0 - smoothstep(size - 9.0, size, dist)


def glow_reach(t, narrow=False):
    """What's left of a halo at t px out from its stroke (inside it, all of
    it). Past GLOW_T0 the glow eases out to nothing by GLOW_T1, so it ends in
    a soft rim that follows the outline instead of being cut off square at the
    edge of its texture, the rectangle of haze the fitted tail used to leave.
    narrow: the look with its glow turned off, a thin rim NOGLOW wide."""
    tt = np.maximum(t, 0.0)
    if narrow:
        return np.exp(-(tt / NOGLOW) ** 2)
    return 1.0 - smoothstep(GLOW_T0, GLOW_T1, tt)


def write_tga(path, alpha):
    """32-bit uncompressed TGA, bottom-left origin (descriptor 0x08), the
    format of the addon's other textures. White RGB, light in alpha."""
    h, w = alpha.shape
    a = np.clip(np.round(alpha * 255.0), 0, 255).astype(np.uint8)
    px = np.full((h, w, 4), 255, np.uint8)
    px[..., 3] = a
    px = px[::-1]
    header = bytes([0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                    w & 255, w >> 8, h & 255, h >> 8, 32, 0x08])
    with open(path, "wb") as fp:
        fp.write(header)
        fp.write(px.tobytes())


def atlas(W, H, cw, ch, C, corner, band, side):
    """Lay a nine-slice atlas out. Columns/rows 0..cw-1 and W-cw..W-1 are the
    corner/side margins, C reference px deep; the middle stretches over the
    plate. corner(a, b, bottom), band(u, b, bottom) and side(a, v) return
    (halo, core); a/b are px out from the frame, u in -1..1 across, v in
    0..1 down. The right half mirrors the left."""
    halo_img = np.zeros((H, W))
    core_img = np.zeros((H, W))

    def margin(n):            # outward distance, outer texel first
        return C - (np.arange(n) + 0.5) * C / n

    m_c, m_r = margin(cw), margin(ch)
    u = -1.0 + 2.0 * (np.arange(W - 2 * cw) + 0.5) / (W - 2 * cw)
    v = (np.arange(H - 2 * ch) + 0.5) / (H - 2 * ch)

    def put(rows, cols, hc):
        halo_img[np.ix_(rows, cols)] = hc[0]
        core_img[np.ix_(rows, cols)] = hc[1]

    top, bot = np.arange(ch), np.arange(H - ch, H)
    left, right = np.arange(cw), np.arange(W - cw, W)
    mid_c, mid_r = np.arange(cw, W - cw), np.arange(ch, H - ch)

    A, Bm = np.meshgrid(m_c, m_r)                 # corner grids (rows = b)
    put(top, left, corner(A, Bm, False))
    put(bot, left, [x[::-1] for x in corner(A, Bm, True)])
    U, Bb = np.meshgrid(u, m_r)
    put(top, mid_c, band(U, Bb, False))
    put(bot, mid_c, [x[::-1] for x in band(U, Bb, True)])
    As, V = np.meshgrid(m_c, v)
    put(mid_r, left, side(As, V))
    # mirror the left margin into the right
    halo_img[:, right] = halo_img[:, left[::-1]]
    core_img[:, right] = core_img[:, left[::-1]]
    return np.clip(halo_img, 0, 1), np.clip(core_img, 0, 1)



# ── Warning ─────────────────────────────────────────────────────────────────
def chamfer_dist(a, b, oh, ov, c):
    """Distance to a stroke running oh above the top edge and ov out from the
    side, joined by a 45-degree cut c long on each leg. Also: inside it?"""
    ah, bv = ov - c, oh - c
    d_h = np.where(a <= ah, np.abs(b - oh), np.hypot(a - ah, b - oh))
    d_v = np.where(b <= bv, np.abs(a - ov), np.hypot(a - ov, b - bv))
    vx, vy = ov - ah, bv - oh
    t = np.clip(((a - ah) * vx + (b - oh) * vy) / (vx * vx + vy * vy), 0.0, 1.0)
    d_c = np.hypot(a - (ah + t * vx), b - (oh + t * vy))
    d = np.minimum(np.minimum(d_h, d_v), d_c)
    inside = (a < ov) & (b < oh) & (a + b < ov + oh - c)
    return d, inside


def warn_weak(a, narrow=False):
    """Down the middle of each side: a soft band of light, no stroke. Its glow
    eases out as the corners' does, from where their side stroke runs.
    narrow: the thin version, peaking where it would otherwise spread."""
    rise = 0.245 * smoothstep(3.0, 6.5, a)
    if narrow:
        return rise * glow_reach(a - 6.5, True)
    return rise * np.exp(-np.maximum(a - 11.0, 0.0) / 24.0) * glow_reach(a - WARN_SIDE_O)


# Corner pins. A target indicator's pin head is a block set at 45 degrees
# round the bar's corner: its faces sit at u + w = R and |u - w| = R (u, w out
# from the corner along each axis), its two points cut flat `tip` out. It pokes
# out past the frame the outline hugs by an amount that depends on the rings
# between them, so the engine works that out per plate and picks the variant
# drawn for the nearest reach in `Q` (the head's R plus where the bar's corner
# sits, past the frame). Variant 0 is the plain corner, for plates without
# pins, and square (no chamfer). The outline is the union of the chamfered
# frame and the head grown by WARN_GAP, its points blunted, so it follows the
# head's faces with sharp joins. One atlas set per head, by file name suffix,
# all in reference pixels:
#   ""     Silver: R a sixth of the bar (its preset's 1 unit), points sharp.
#   "Pins" Pins (UI-ItemSockets, measured off the texture): faces 9 texels out
#          of its 16-texel crop, points cut flat by the crop's edge at 8; the
#          crop is 4 units of a tenth of the bar, so 5.7 px a unit. Its Q are
#          closer together near R, where the larger plates land.
WARN_E = 26.0                 # how far a corner cell reaches in past the frame
WARN_GAP = 2.0
WARN_HEADS = {
    "": dict(R=9.5, tip=9.5, Q=tuple(1.5 * i for i in range(8))),
    "Pins": dict(R=2.25 * 5.7, tip=2.0 * 5.7, Q=(0.0, 3.0, 5.5, 7.5, 9.25, 10.75, 11.8, 12.8)),
}
WARN_FADE0, WARN_FADE_LEN = 13.4, 8.0    # side stroke into the weak band, px down
WARN_CELL, WARN_PAD = 128, 8             # texels per cell, gutter on each side
# The joined version: the side is a full stroke from corner to corner, the
# wraps standing out from it. Below JOIN0 + JOIN_LEN px down the side the
# stroke has the side's own profile, the same in the top and bottom cells, so
# the two meet without a seam.
WARN_JOIN0, WARN_JOIN_LEN = 4.0, 8.0
# Thicker outlines (the warning look's `thickness` setting): the stroke grows
# outward by WARN_THICK[n - 1] px - its inner edge stays put, so it still
# clears the pins - and its light is measured from its outer edge. Level 1 is
# the plain line; each level is its own atlas, laid out the same.
WARN_THICK = (0.0, 1.5, 3.0, 4.5)


def seg_dist(px, py, x0, y0, x1, y1):
    vx, vy = x1 - x0, y1 - y0
    t = np.clip(((px - x0) * vx + (py - y0) * vy) / (vx * vx + vy * vy), 0.0, 1.0)
    return np.hypot(px - (x0 + t * vx), py - (y0 + t * vy))


def pin_dist(u, w, R, tip):
    """Signed distance to a pin's wrap shape: the nail head grown by WARN_GAP.
    u, w: px out from the bar's corner along the side and the top/bottom. The
    head's faces sit at u + w = R and |u - w| = R, its points cut flat `tip`
    out along each axis; its inner end is far inside the frame, where the
    union never shows it."""
    k = R + WARN_GAP * np.sqrt(2.0)
    m = tip + WARN_GAP                          # the blunted points
    D = 60.0
    pts = [(k - m, m), (m, k - m), (m, m - k), ((k - D) / 2, (-D - k) / 2),
           ((-D - k) / 2, (k - D) / 2), (m - k, m)]
    d = np.full(np.shape(u), np.inf)
    for (x0, y0), (x1, y1) in zip(pts, pts[1:] + pts[:1]):
        d = np.minimum(d, seg_dist(u, w, x0, y0, x1, y1))
    inside = (u + w < k) & (np.abs(u - w) < k) & (u < m) & (w < m) & (u + w > -D)
    return np.where(inside, -d, d)


def stroke_band(sd, w):
    """sd re-measured from a stroke w px wide whose inner edge is the line
    sd = 0: zero across the stroke, the distance from its outer edge beyond."""
    return np.where(sd > w, sd - w, np.minimum(sd, 0.0))


def warn_side(t, sd):
    """The joined side's stroke, (halo, core): halfway between the top and
    bottom edges' profiles. t: where its glow is measured from, sd: its line."""
    h = 0.5 * (halo(WARN_TOP, t) + halo(WARN_BOT, t))
    k = 0.5 * (WARN_TOP["k"] * gauss(sd, WARN_TOP["sig"]) +
               WARN_BOT["k"] * gauss(sd, WARN_BOT["sig"]))
    return h, k


# How far out from a square corner its glow turns from square to round.
GLOW_ROUND = 6.0


def warn_cell(a, b, bottom, q, joined=False, thick=0.0, head=WARN_HEADS[""], narrow=False):
    """One corner cell: a px out from the side edge, b px out from the top (or
    bottom) edge, both negative inside the frame. q: the pin's reach past the
    frame, 0 for no pin. joined: the side carried through as a stroke. thick:
    how much wider than the plain line the stroke is. head: the pin's shape,
    a WARN_HEADS entry. narrow: the glow turned off (glow_reach)."""
    P = WARN_BOT if bottom else WARN_TOP
    if q > 0:
        d, inside = chamfer_dist(a, b, P["o"], WARN_SIDE_O, WARN_CHAMF)
        sd = np.where(inside, -d, d)
        c = q - head["R"]                           # the bar's corner, both axes
        sd = stroke_band(np.minimum(sd, pin_dist(a - c, b - c, head["R"], head["tip"])), thick)
        t = sd                                      # true distances: its glow is round
    else:
        # No pin: a sharp corner, no cut. The larger of the two edges' signed
        # distances, so the stroke stays square round it. Its glow starts out
        # square too and turns round further out, as light off a corner does:
        # measured square from the corner's point it reached as far out
        # across the diagonal as along the edges, and drew a box.
        sd = stroke_band(np.maximum(a - WARN_SIDE_O, b - P["o"]), thick)
        r = np.hypot(np.maximum(a - WARN_SIDE_O - thick, 0.0), np.maximum(b - P["o"] - thick, 0.0))
        t = np.where(sd > 0, sd + smoothstep(0.0, GLOW_ROUND, sd) * (r - sd), sd)
    # The wrap rejoins the side R + GAP*sqrt2 - SIDE_O down (Pins: 10.3), always
    # above the fade.
    fade0 = WARN_FADE0
    f = outer_fade(np.maximum(a, b), WARN_C)
    g = glow_reach(t, narrow)
    if joined:
        w = 1.0 - smoothstep(WARN_JOIN0, WARN_JOIN0 + WARN_JOIN_LEN, -b)
        sh, sk = warn_side(t, sd)
        h = (w * halo(P, t) + (1.0 - w) * sh) * g
        k = w * P["k"] * gauss(sd, P["sig"]) + (1.0 - w) * sk
        return h * f, k * f
    w = 1.0 - smoothstep(fade0, fade0 + WARN_FADE_LEN, -b)
    h = w * halo(P, t) * g + (1.0 - w) * warn_weak(a, narrow)
    k = w * P["k"] * gauss(sd, P["sig"])
    return h * f, k * f


def warning_atlas(joined=False, thick=0.0, head=WARN_HEADS[""], narrow=False):
    """512x512 of 128-texel cells: variant i's top-left corner at column i%4,
    row i//4, and its bottom-left corner two rows further down, stored upside
    down (outer row last). Each cell spans WARN_C out to WARN_E in on both
    axes, outer texel first, inside an 8-texel gutter: zeros on the outer
    sides, the edge texels repeated on the inner ones, so neither bilinear
    filtering nor the smaller mip levels pull in the next cell. The engine
    draws the bands and sides from the inner gutters, where the art is uniform
    along the edge: the top band's profile at WARN_E in, the weak side band
    below every variant's fade (joined: the side's own stroke)."""
    S, P = WARN_CELL, WARN_PAD
    n = S - 2 * P
    m = WARN_C - (np.arange(n) + 0.5) * (WARN_C + WARN_E) / n
    A, B = np.meshgrid(m, m)                        # rows = b, cols = a
    halo_img, core_img = np.zeros((4 * S, 4 * S)), np.zeros((4 * S, 4 * S))
    for i, q in enumerate(head["Q"]):
        x0, y0 = (i % 4) * S, (i // 4) * S
        for bottom in (False, True):
            for img, cell in zip((halo_img, core_img), warn_cell(A, B, bottom, q, joined, thick, head, narrow)):
                cell = np.pad(cell, ((P, 0), (P, 0)))
                cell = np.pad(cell, ((0, P), (0, P)), mode="edge")
                if bottom:
                    img[2 * S + y0:3 * S + y0, x0:x0 + S] = cell[::-1]
                else:
                    img[y0:y0 + S, x0:x0 + S] = cell
    return np.clip(halo_img, 0, 1), np.clip(core_img, 0, 1)


# ── Overaggro ───────────────────────────────────────────────────────────────
def red_line(P, t):
    """(broad halo, line bump, core) at t px out from the stroke. The broad
    halo eases out as the warning's does (glow_reach): its fitted tail was
    still lit where the texture ends, and was cut off square there."""
    tt = np.maximum(t, 0)
    b0 = P["b1"] + P["b2"]
    broad = np.where(t >= 0, P["b1"] * np.exp(-tt / P["l1"]) + P["b2"] * np.exp(-tt / P["l2"]),
                     b0 * np.exp(np.minimum(t, 0) / SPILL)) * glow_reach(t)
    bump = P["a"] * np.exp(-(np.abs(t) / P["lam"]) ** 3)
    return broad, bump, P["k"] * gauss(t, P["sig"])


def red_top_broad(u):
    return 0.5 + 0.5 * np.exp(-u * u / (2 * 0.45 ** 2))


def red_top_line(u):
    return np.exp(-(np.abs(u) / 0.6) ** 5)


def red_bot_line(u):
    return np.exp(-u * u / (2 * 0.16 ** 2))


def bar_points(n_y=96, n_x=5):
    ys = np.linspace(BAR_Y0 - BAR_TAPER, BAR_Y1 + BAR_TAPER, n_y)
    xs = np.linspace(-BAR_HALF, BAR_HALF, n_x)
    wy = np.clip(np.minimum(ys - (BAR_Y0 - BAR_TAPER), (BAR_Y1 + BAR_TAPER) - ys) / (2 * BAR_TAPER), 0, 1)
    dy = ys[1] - ys[0]
    return [(-BAR_C + x, y, w * dy / n_x) for y, w in zip(ys, wy) for x in xs]


BAR_PTS = bar_points()


def bar_light(X, Y):
    """Line-light halo of the left accent bar. X: px from the frame's left edge
    (negative outside), Y: px below its top edge."""
    w1, l1, w2, l2 = BAR_K
    out = np.zeros_like(X, dtype=float)
    for px, py, w in BAR_PTS:
        r = np.hypot(X - px, Y - py)
        out += w * (w1 * np.exp(-r / l1) + w2 * np.exp(-(r / l2) ** 2))
    return out


def bar_reach(X, Y):
    """The accent bar's light eased out as the warning's glow is (glow_reach),
    measured out from the bar's outer face and round its ends, so it ends in a
    soft rim round the bar instead of a box. Between the bar and the plate it
    stays as it was. X, Y as for bar_light."""
    dx = np.maximum(-X - (BAR_C + BAR_HALF), 0.0)
    dy = np.maximum(np.maximum(BAR_Y0 - Y, Y - BAR_Y1), 0.0)
    return glow_reach(np.hypot(dx, dy))


def bar_mask(a, y, half):
    across = 1.0 - smoothstep(half - 0.6, half + 0.9, np.abs(a - BAR_C))
    along = smoothstep(BAR_Y0 - BAR_TAPER, BAR_Y0 + BAR_TAPER, y) * \
        (1.0 - smoothstep(BAR_Y1 - BAR_TAPER, BAR_Y1 + BAR_TAPER, y))
    return across * along


def red_corner(a, b, bottom):
    P = RED_BOT if bottom else RED_TOP
    broad, _, _ = red_line(P, b - P["o"])
    edge = 1.0 if bottom else red_top_broad(1.0)
    cap = broad * edge * np.exp(-a / (10.0 if bottom else 6.5))
    Y = REF_FRAME_H + b if bottom else -b
    # The bands don't carry the bar's light, so ease it in away from them.
    bar = bar_light(-a, Y) * bar_reach(-a, Y) * smoothstep(0.0, 12.0, a)
    f = outer_fade(np.maximum(a, b), RED_C)
    return (cap + bar) * f, np.zeros_like(a)


def red_band(u, b, bottom):
    P = RED_BOT if bottom else RED_TOP
    broad, bump, core = red_line(P, b - P["o"])
    if bottom:
        line = red_bot_line(u)
        h = broad + bump * line
    else:
        line = red_top_line(u)
        h = broad * red_top_broad(u) + bump * line
    f = outer_fade(b, RED_C)
    return h * f, core * line * f


def red_side(a, v):
    y = v * REF_FRAME_H
    h = bar_light(-a, y) * bar_reach(-a, y) + BAR_BODY * bar_mask(a, y, BAR_HALF)
    c = BAR_CORE * bar_mask(a, y, BAR_HALF - 0.5)
    f = outer_fade(a, RED_C)
    return h * f, c * f


# ── Meter ───────────────────────────────────────────────────────────────────
def make_meter(w=256, n=64):
    u = -1.0 + 2.0 * (np.arange(w) + 0.5) / w
    b = METER_C - (np.arange(n) + 0.5) * METER_C / n          # outer row first
    U, Bb = np.meshgrid(u, b)
    k = np.clip(1.0 - U * U, 1e-3, 1.0)
    amp, reach = k ** METER_ALPHA, k ** METER_BETA
    t = Bb - METER["o"]
    h = amp * halo(METER, t / reach)
    c = METER["k"] * gauss(t, METER["sig"]) * k ** METER_GAMMA
    f = outer_fade(Bb, METER_C)
    return np.clip(h * f, 0, 1), np.clip(c * f, 0, 1)


# ── Build ───────────────────────────────────────────────────────────────────
# Atlas layouts, mirrored in NameplateData.lua (THREAT_INDICATOR_ART).
LAYOUT = {
    "ThreatWarning":   dict(W=4 * WARN_CELL, H=4 * WARN_CELL, cell=WARN_CELL, pad=WARN_PAD,
                            C=WARN_C, E=WARN_E),
    "ThreatOveraggro": dict(W=256, H=256, cw=64, ch=64, C=RED_C),
}
for _h in WARN_HEADS:
    for _n in range(1, len(WARN_THICK) + 1):
        for _nm in ("ThreatWarning", "ThreatWarningJoined"):
            LAYOUT[_nm + _h + (str(_n) if _n > 1 else "")] = LAYOUT["ThreatWarning"]


def build():
    """name -> (halo, core) or, for the warning outline, (halo, core, the halo
    with its glow turned off)."""
    lr = LAYOUT["ThreatOveraggro"]
    out = {}
    for h, head in WARN_HEADS.items():
        for n, w in enumerate(WARN_THICK, 1):
            sfx = h + (str(n) if n > 1 else "")
            for name, joined in (("ThreatWarning", False), ("ThreatWarningJoined", True)):
                hl, core = warning_atlas(joined=joined, thick=w, head=head)
                bare = warning_atlas(joined=joined, thick=w, head=head, narrow=True)[0]
                out[name + sfx] = (hl, core, bare)
    out["ThreatOveraggro"] = atlas(lr["W"], lr["H"], lr["cw"], lr["ch"], lr["C"],
                                   red_corner, red_band, red_side)
    out["ThreatMeter"] = make_meter()
    return out


def main(out_dir):
    os.makedirs(out_dir, exist_ok=True)
    for name, imgs in build().items():
        halo_img, core_img = imgs[0], imgs[1]
        write_tga(os.path.join(out_dir, name + ".tga"), halo_img)
        write_tga(os.path.join(out_dir, name + "Core.tga"), core_img)
        if len(imgs) > 2:
            write_tga(os.path.join(out_dir, name + "NoGlow.tga"), imgs[2])
        print(f"{name}: {halo_img.shape[1]}x{halo_img.shape[0]}  "
              f"halo max {halo_img.max():.2f}  core max {core_img.max():.2f}")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else ".")
