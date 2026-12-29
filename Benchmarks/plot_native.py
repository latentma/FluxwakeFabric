#!/usr/bin/env python3
"""Check the presentation intervals and draw matched local and distributed probe tests."""
import argparse
import csv
import json
import math
from pathlib import Path
from xml.sax.saxutils import escape

DOC = Path(__file__).resolve().parents[1] / "docs"


def p99(xs):
    return sorted(xs)[math.ceil(.99 * len(xs)) - 1]


def read_runs():
    with (DOC / "data/native-raster.csv").open(encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    data = json.loads((DOC / "data/native-intervals.json").read_text())
    gaps = {r["run"]: r["gaps_ms"] for r in data}
    if [r["run"] for r in rows] != list(gaps) or len(data) != len(gaps):
        raise ValueError("Missing or duplicate run")
    runs = {}
    for r in rows:
        key = r["run"]
        dt = gaps[key]
        if len(dt) != int(r["intervals"]) or not all(math.isfinite(t) and t > 0 for t in dt):
            raise ValueError(f"{key} has invalid frame intervals")
        for metric, value in (("p99_ms", p99(dt)), ("fps", 1000 * len(dt) / sum(dt)),
                              ("covered_s", sum(dt) / 1000)):
            if abs(float(r[metric]) - value) > 0.0001:
                raise ValueError(f"{key} has an inconsistent {metric}")
        if sum(t > 1000 * 2.5 / 120 for t in dt) != int(r["over_20_833_ms"]):
            raise ValueError(f"{key} has an inconsistent long-frame count")
        if r["placement"] != "off":
            for side in ("near", "far"):
                if not (0 < int(r[side + "_distinct"]) <= int(r[side + "_batches"])
                        and 0 < int(r[side + "_projected"]) <= len(dt) + 1):
                    raise ValueError(f"{key} has inconsistent probe counts")
        runs[key] = r
    return runs, gaps


def compare(runs, gaps, a_ids, b_ids):
    def pool(keys):
        flat = [x for k in keys for x in gaps[k]]
        return 1000 * len(flat) / sum(flat), p99(flat), 100 * sum(x > 20.8333333333 for x in flat) / len(flat)
    if len(a_ids) != len(b_ids) or not a_ids:
        raise ValueError("Unpaired conditions")
    for a, b in zip(a_ids, b_ids):
        if runs[a]["placement"] != "local" or runs[b]["placement"] != "workers":
            raise ValueError("Local must be first")
        for field in ("workload", "pacing", "target_hz", "rays", "refresh", "duration_s",
                      "near_triangles", "far_triangles"):
            if runs[a][field] != runs[b][field]:
                raise ValueError(f"{field} mismatch")
    return pool(a_ids), pool(b_ids)


def chart():
    runs, gaps = read_runs()
    pairs = [
        ("Hold · fixed 60", "128", ["n01"], ["n02"]),
        ("Hold · adaptive 60", "128", ["n03"], ["n04"]),
        ("Hold · adaptive 60", "512", ["n05"], ["n06"]),
        ("Hold · target 120", "128", ["n08"], ["n07"]),
        ("Strafe · adaptive 60", "512", ["n10", "n13"], ["n11", "n12"]),
    ]
    dark, white, gray, local, remote = "#0a192b", "#f7fbff", "#b6c8df", "#95baff", "#62e2d0"
    height = 323 + len(pairs) * 94
    svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="1120" height="{height}" viewBox="0 0 1120 {height}" role="img" aria-labelledby="title desc">',
           '<title id="title">Frame rate with local and remote diffuse lighting probes</title>',
           '<desc id="desc">Each pair keeps the rendering target, scene and ray count fixed. The two workers compute near and far lighting while the host still renders the scene.</desc>',
           f'<rect width="1120" height="{height}" rx="22" fill="{dark}"/>',
           '<g font-family="Helvetica Neue,Arial,sans-serif">']

    def text(x, y, s, size=21, color=white, end=False, bold=False):
        side = "end" if end else "start"
        weight = "700" if bold else "400"
        svg.append(f'<text x="{x}" y="{y}" text-anchor="{side}" font-size="{size}" fill="{color}" font-weight="{weight}">{escape(s)}</text>')

    def box(x, y, w, h, color):
        svg.append(f'<rect x="{x}" y="{y}" width="{w:.2f}" height="{h}" rx="3" fill="{color}"/>')

    text(40, 56, "Can two more GPUs improve frame rate?", 37, bold=True)
    text(40, 98, "Native 3456 × 2234   /   4× MSAA   /   full raster   /   no frame generation", 22, gray)
    for x, color, name in [(40, local, "One Mac"), (214, remote, "Three Macs")]:
        box(x, 125, 17, 17, color)
        text(x+28, 141, name, 21, color, bold=True)
    text(1080, 141, "Lower P99 means shorter frame gaps.", 20, gray, end=True)
    text(40, 190, "Workload & target", 20, gray)
    text(338, 190, "Rays", 20, gray, end=True)
    text(384, 190, "Presented FPS", 20, gray)
    text(854, 190, "P99 ms", 20, gray, end=True)
    text(1080, 190, "Over 20.83 ms", 20, gray, end=True)
    for i, (name, rays, a_ids, b_ids) in enumerate(pairs):
        p = compare(runs, gaps, a_ids, b_ids)
        y = 207 + i * 94
        box(40, y, 1040, 1, "#284053")
        text(40, y+54, name, 21)
        text(338, y+54, rays, 21, gray, end=True)
        for j, ((rate, tail, long_frames), color) in enumerate(zip(p, [local, remote])):
            z = y + 35 + 35*j
            box(384, z-14, 242, 13, "#20364c")
            box(384, z-14, 242 * rate / 120, 13, color)
            text(720, z, f"{rate:.2f}", 22, color, True, True)
            text(854, z, f"{tail:.2f}", 22, color, True)
            text(1080, z, f"{long_frames:.2f}%", 22, color, True)
    text(40, height-70, "Each bar spans 0–120 FPS. Rays are directions per probe. Targets are requests in Hz.", 20, gray)
    text(40, height-35, "Frame gaps use actual presentations. Fixed and adaptive pacing use different display policies.", 19, gray)
    svg.append("</g></svg>")
    return "\n".join(svg) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    path = DOC / "assets/native-raster.svg"
    result = chart()
    if parser.parse_args().check:
        if path.read_text(encoding="utf-8") != result:
            raise SystemExit("Regenerate the native raster chart")
    else:
        path.write_text(result, encoding="utf-8")
