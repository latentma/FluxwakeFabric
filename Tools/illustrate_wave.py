"""Build the README schematic from a small numerical example (CPU only).

Usage on macOS with Python 3.12+, NumPy, SciPy and Pillow:
    python3 Tools/illustrate_wave.py docs/assets/one-world.gif

Like Sources/Fluid/Wave.metal, this uses staggered velocities, a Courant
number of 0.36 and two one-plane exchanges per slab per step. For clarity
we use a longer volume, one central wave packet, and no solid obstacle.
The three local NumPy partitions model peers. No hardware timings are used.
"""

import argparse
from functools import lru_cache
from math import cos
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from scipy.ndimage import gaussian_filter, map_coordinates

N, FRAMES = 48, 100
DT = np.float32(0.36)


def advance(state):
    p, vx, vy, vz = state
    # Each slab gives its low pressure plane to its previous neighbor.
    high = np.roll(p[:, 0], -1, axis=0)
    vx -= DT * (np.roll(p, -1, axis=3) - p)
    vy -= DT * (np.roll(p, -1, axis=2) - p)
    vz[:, :-1] -= DT * (p[:, 1:] - p[:, :-1])
    vz[:, -1] -= DT * (high - p[:, -1])
    # Each slab gives its updated high normal velocity to its next neighbor.
    low = np.roll(vz[:, -1], 1, axis=0)
    divergence = (vx - np.roll(vx, 1, axis=3)) + (vy - np.roll(vy, 1, axis=2))
    divergence[:, 1:] += vz[:, 1:] - vz[:, :-1]
    divergence[:, 0] += vz[:, 0] - low
    p -= DT * divergence


def simulate():
    z, y, x = np.ogrid[: 3 * N, :N, :N]
    z, y, x = z - 1.5 * N + 0.5, y - N / 2 + 0.5, x - N / 2 + 0.5
    envelope = np.exp(-0.5 * ((x / 7.5) ** 2 + (y / 11) ** 2 + (z / 4.6) ** 2))
    seed = envelope * np.cos(0.78 * z)
    slabs = np.zeros((4, 3, N, N, N), dtype=np.float32)
    slabs[0] = seed.reshape(3, N, N, N)
    full = slabs.copy().reshape(4, 1, 3 * N, N, N)
    frames = []
    for step in range(FRAMES * 2):
        advance(slabs)
        advance(full)
        if not np.array_equal(slabs.view(np.uint32).reshape(full.shape), full.view(np.uint32)):
            raise ValueError(f"Partition mismatch at step {step + 1}")
        if step % 2 == 1:
            # A central section. Only this visualization is interpolated.
            frames.append(slabs[0, :, :, N // 2, :].reshape(3 * N, N).T.copy())
    return np.stack(frames)


W, H, S = 1024, 512, 2
INK = np.array([242, 248, 255])
TINT = np.array([[68, 235, 214], [171, 145, 255], [255, 172, 92]])
CENTERS = (202, 512, 822)


def color(rgb):
    return tuple(np.clip(rgb, 0, 255).astype(int))


@lru_cache(None)
def font(size, mono, chinese):
    if chinese:
        return ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", size * S)
    face = "SFNSMono.ttf" if mono else "HelveticaNeue.ttc"
    return ImageFont.truetype("/System/Library/Fonts/" + face, size * S, index=0 if mono else 1)


def label(d, x, y, text, size, rgb=INK, anchor="mm", mono=False):
    d.text(
        (x * S, y * S), text, font=font(size, mono, not text.isascii()), fill=color(rgb), anchor=anchor
    )


def rect(d, bounds, fill, radius=0, outline=None):
    d.rounded_rectangle(tuple(int(b * S) for b in bounds), radius * S, fill, outline, width=S)


def line(d, pts, rgb, width=1):
    d.line([(round(x * S), round(y * S)) for x, y in pts], fill=rgb, width=round(width * S))


def dot(d, x, y, r, rgb):
    d.ellipse([(x - r) * S, (y - r) * S, (x + r) * S, (y + r) * S], rgb)


def machine(d, x, tint, laptop):
    # Front elevation, silver case and display drawn at 2x.
    if laptop:
        rect(d, (x - 68, 79, x + 68, 164), "#05070e", 6, "#8397ac")
        rect(d, (x - 64, 83, x + 64, 158), "#0c2234", 3)
        rect(d, (x - 9, 82, x + 9, 86), "#020712", 2)
        rect(d, (x - 81, 162, x + 81, 168), "#adbbc9", 3)
        rect(d, (x - 80, 162, x + 80, 164), "#dce2e9", 1)
        rect(d, (x - 14, 162, x + 14, 165), "#7d8999", 2)
    else:
        rect(d, (x - 53, 161, x + 53, 169), "#182232", 4)
        for y in range(105, 124):
            radius = 53 + min((y - 105) * 1.1, 12)
            line(
                d,
                [(x - radius, y), (x + radius, y)],
                color([176 + y - 105, 186 + y - 105, 202 + y - 105]),
                1.5,
            )
        rect(d, (x - 65, 118, x + 65, 165), "#c4ccdc", 7)
        for k in range(-64, 65):
            light = 170 + 38 * cos((k + 30) * 0.027) - 53 * (abs(k) / 65) ** 12
            edge = 5 * max(0, (abs(k) - 58) / 6) ** 2
            line(d, [(x + k, 120 + edge), (x + k, 164 - edge)], color([light, light + 8, light + 20]), 1)
        line(d, [(x - 60, 119), (x + 60, 119)], "#f4f6ff")
        for dx in (-48, -34):
            rect(d, (x + dx, 138, x + dx + 9, 142), "#1b2330", 2)
        rect(d, (x - 15, 139, x + 9, 142), "#212938", 1)
        dot(d, x + 47, 141, 2, "#ffffff")
    line(d, [(x - 48, 171), (x + 48, 171)], color(tint * 0.58), 1.5)


def backdrop(zh):
    y, x = np.ogrid[: H * S, : W * S]
    x, y = x.astype("f") / S, y.astype("f") / S
    base = np.empty((H * S, W * S, 3), np.float32)
    base[:] = [7, 15, 28]
    for cx, tint in zip(CENTERS, TINT):
        spot = np.exp(-(((x - cx) / 96) ** 2) - ((y - 155) / 53) ** 2)
        wash = np.exp(-(((x - cx) / 205) ** 2) - ((y - 360) / 113) ** 2)
        base += (spot * 0.24 + wash * 0.095)[..., None] * tint
    canvas = Image.fromarray(base.astype("uint8"))
    d = ImageDraw.Draw(canvas)
    title = "三台 Mac，同一个世界" if zh else "Three Macs. One world."
    label(d, 36, 36, title, 31, anchor="lm")
    # Periodic end link between Mac 01 and Mac 03.
    line(
        d,
        [
            (121, 136),
            (72, 136),
            (60, 124),
            (60, 77),
            (72, 65),
            (952, 65),
            (964, 77),
            (964, 124),
            (952, 136),
            (887, 136),
        ],
        "#435774",
        1.3,
    )
    for i, (cx, tint) in enumerate(zip(CENTERS, TINT)):
        machine(d, cx, tint, i == 0)
        label(d, cx, 196, f"Mac 0{i + 1}", 22, tint)
        line(d, [(cx, 215), (cx, 240)], color(tint * 0.6), 1.5)
        for dx in (-1, 1):
            line(d, [(cx, 240), (cx + dx * 130, 240), (cx + dx * 130, 249)], color(tint * 0.65), 1)
    for cx in [357, 667]:
        label(d, cx, 102, "边界交换" if zh else "HALO", 16, [193, 214, 237], mono=True)
        for j in [-1, 1]:
            y = 139 + j * 9
            line(d, [(cx - 55, y), (cx + 55, y)], "#54647d", 1.25)
            line(d, [(cx + j * 47, y - 5), (cx + j * 55, y), (cx + j * 47, y + 5)], "#94a5bd", 1.5)
    return canvas


def links(d, frame, p, zh):
    # Mac 01's screen shows the center trace from the assembled section.
    for i in range(3):
        tx = np.linspace(140 + i * 41.3, 140 + (i + 1) * 41.3, N)
        for j in range(8):
            yy = 113 + j * 3.2 - 24 * np.tanh(p[10 + j * 4, i * N : (i + 1) * N] * 4)
            line(d, list(zip(tx, yy)), color(TINT[i] * (1 - 0.13 * abs(j - 4))), 0.8)
    path = np.array(
        [
            (121, 136),
            (72, 136),
            (60, 124),
            (60, 77),
            (72, 65),
            (952, 65),
            (964, 77),
            (964, 124),
            (952, 136),
            (887, 136),
        ]
    )
    length = np.r_[0, np.cumsum(np.linalg.norm(np.diff(path, axis=0), axis=1))]
    for k in [0, 2]:
        phase = (frame % 25) / 25 if k == 0 else 1 - (frame % 25) / 25
        for i in range(16, -1, -1):
            distance = np.clip(length[-1] * phase + (k - 1) * i * 1.8, 0, length[-1])
            px, py = (np.interp(distance, length, axis) for axis in path.T)
            dot(d, px, py, 1.2 if i else 3.5, color(TINT[k] * (1 - i / 21)))
    if frame < 23:
        caption = "压力脉冲从 Mac 02 发出" if zh else "A pressure pulse starts on Mac 02"
    elif frame < 45:
        caption = "相邻的 Mac 交换边界数据" if zh else "Neighbors exchange boundary values"
    elif frame < 85:
        caption = (
            "同一道波在 Mac 01 和 Mac 03 上继续传播"
            if zh
            else "The same wave continues on Macs 01 and 03"
        )
    else:
        caption = "第三条链路把网格两端连起来" if zh else "The outer edges meet across the third link"
    label(d, W / 2, 478, caption, 22, [221, 232, 247])
    label(d, W - 38, 36, f"STEP {(frame + 1) * 2:03d} / 200", 18, [171, 200, 226], "rm", True)
    for k, cx in enumerate([357, 667]):
        for j in [-1, 1]:
            pigment = TINT[k if j == 1 else k + 1]
            cycle = ((frame % 10) / 10 + (0.5 if j < 0 else 0)) % 1
            y = 139 + j * 9
            for t in range(20):
                x = cx + j * (-55 + 110 * cycle - t)
                if abs(x - cx) < 56:
                    line(d, [(x, y - 1.3), (x, y + 1.3)], color(pigment * (1 - t / 25)))
            dot(d, cx + j * (-55 + 110 * cycle), y, 3.3, color(pigment))
    for x, c in zip(CENTERS, TINT):
        dot(d, x, 215 + 25 * (frame % 10) / 10, 2.6, color(c))


def scene(bg, n, p, zh):
    # Orthographic relief of one continuous cross-section. Color marks ownership.
    canvas = bg.copy()
    d = ImageDraw.Draw(canvas)
    links(d, n, p, zh)
    v, u = np.mgrid[-0.5:0.5:55j, -0.5:0.5:577j]
    height = map_coordinates(p, [(v + 0.5) * (N - 1), (u + 0.5) * (3 * N - 1)], order=3)
    h = np.tanh(height * 3.15)
    x = W / 2 + u * (880 + 125 * v)
    y = 351 + 150 * v - 72 * h
    # Approximate illumination from the projected grid and pressure amplitude.
    lum = np.clip(abs(h) * 1.05 + 0.38 * abs(np.gradient(h, axis=1)) * 3, 0, 1)
    for j, c in enumerate(TINT):
        l, r = j * 192, (j + 1) * 192
        vertices = [(x[i, k], y[i, k]) for i, k in ((0, l), (0, r), (-1, r), (-1, l))]
        d.polygon([(a * S, b * S) for a, b in vertices], fill=color(c * 0.077 + [5, 11, 20]))
        for k in range(l, r + 1, 12):
            line(d, list(zip(x[:, k], y[:, k])), color(c * 0.22 + [3, 7, 16]), 0.65)
        for i in range(len(x)):
            for k in range(l, r, 8):
                b = lum[i, k : k + 8].mean()
                rgb = c * (0.38 + 0.57 * b) + (255 - c) * b**3 * 0.50
                line(d, list(zip(x[i, k : k + 9], y[i, k : k + 9])), color(rgb), 0.75 + 0.66 * b)
        line(d, list(zip(x[-1, l : r + 1], y[-1, l : r + 1])), color(0.8 * c), 1.5)
    for k in (192, 384):
        line(d, list(zip(x[:, k], y[:, k])), "#ebf9ff", 1.5)
        dot(d, x[-1, k], y[-1, k], 3, "#e7fafa")
    # Bloom the luminous ridges without washing out the quiet cells.
    rgb = np.asarray(canvas.resize((W, H), Image.Resampling.LANCZOS)).astype("f")
    panel = rgb[225:462]
    light = (panel * np.maximum(0, panel.max(axis=2, keepdims=True) - 62) / 187)[::2, ::2]
    glow = gaussian_filter(light, (3.6, 3.6, 0)) + 0.8 * gaussian_filter(light, (9, 9, 0))
    panel += 0.55 * glow.repeat(2, 0).repeat(2, 1)[: len(panel)]
    return Image.fromarray(np.clip(rgb, 0, 255).astype("uint8"))


def encode(samples, target, zh):
    bg = backdrop(zh)
    frames = []
    for i, p in enumerate(samples):
        frame = scene(bg, i, p, zh).resize((880, 440), Image.Resampling.LANCZOS)
        if i == 33:
            # Still for readers who prefer reduced motion, at the two inner cuts.
            frame.save(target.with_suffix(".png"), optimize=True)
        frames.append(frame)
    # Use one palette and no dithering so quiet areas remain stable.
    atlas = np.vstack([np.asarray(f)[::3, ::3] for f in frames[::5]])
    highlights = atlas[atlas.max(axis=2) > 80]
    highlights = highlights[: len(highlights) // atlas.shape[1] * atlas.shape[1]].reshape(
        -1, atlas.shape[1], 3
    )
    palette = Image.fromarray(np.vstack([atlas, highlights, highlights])).quantize(colors=248)
    indexed = []
    last = None
    for frame in frames:
        # Suppress sub-palette noise in the GIF. Simulation arrays stay untouched.
        pixels = np.asarray(frame)
        if last is not None:
            quiet = np.max(np.abs(pixels.astype("i2") - last), axis=2) < 6
            pixels = np.where(quiet[:, :, None], last, pixels)
        last = pixels
        indexed.append(Image.fromarray(pixels).quantize(palette=palette, dither=Image.Dither.NONE))
    indexed[0].save(
        target,
        save_all=True,
        append_images=indexed[1:],
        loop=0,
        duration=[80] * (FRAMES - 1) + [600],
        disposal=1,
        optimize=True,
    )
    with Image.open(target) as gif:
        if gif.n_frames != FRAMES or gif.info.get("loop") != 0:
            raise ValueError("Expected a looping 100-frame GIF")
    print(target, target.stat().st_size, "bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", type=Path)
    args = parser.parse_args()
    samples = simulate()
    print("200 steps match the single-domain FP32 reference bit for bit")
    encode(samples, args.target, False)
    encode(samples, args.target.with_suffix(".zh-CN.gif"), True)
