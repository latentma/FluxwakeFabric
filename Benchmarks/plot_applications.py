#!/usr/bin/env python3
"""Rebuild the two historical application charts, or verify them with --check.

Inputs are under docs/data. The timer boundaries and experiment design are in
docs/applications.md. This script needs only the Python standard library.
"""

import argparse
import csv
import json
import math
from collections import defaultdict
from pathlib import Path
from statistics import median
from xml.etree import ElementTree as ET

DOCS = Path(__file__).resolve().parents[1] / "docs"
DATA = DOCS / "data"
BG, TRACK, LINE = "#071422", "#182d43", "#294359"
INK, SUB = "#f1f7ff", "#b5cbe0"
MINT, BLUE, VIOLET, ORANGE = "#5af2bc", "#80bcff", "#c2a9ff", "#ffb777"
WIDTH, LEFT, RIGHT = 924, 36, 888


def require(ok, detail):
    if not ok:
        raise ValueError(detail)


class Chart:
    def __init__(self, title, subtitle, description, height):
        self.root = ET.Element("svg", {
            "xmlns": "http://www.w3.org/2000/svg", "width": str(WIDTH), "height": str(height), "viewBox": f"0 0 {WIDTH} {height}",
            "role": "img", "aria-labelledby": "title desc",
        })
        ET.SubElement(self.root, "title", id="title").text = title
        ET.SubElement(self.root, "desc", id="desc").text = description
        ET.SubElement(self.root, "rect", width=str(WIDTH), height=str(height), rx="24", fill=BG)
        self.g = ET.SubElement(self.root, "g", {"font-family": "Helvetica Neue,Arial,sans-serif"})
        self.label(LEFT, 55, title, 37, INK, bold=True)
        self.label(RIGHT, 52, "Historical study", 22, VIOLET, "end", True)
        self.label(LEFT, 93, subtitle, 24, SUB)
        self.rule(116)

    def label(self, x, y, text, size=23, color=INK, align="start", bold=False):
        ET.SubElement(self.g, "text", {
            "x": str(x), "y": str(y), "font-size": str(size), "text-anchor": align,
            "font-weight": "bold" if bold else "normal", "fill": color,
        }).text = text

    def line(self, path, color=LINE, dashed=False):
        shape = ET.SubElement(self.g, "path", d=path, stroke=color, fill="none")
        if dashed:
            shape.set("stroke-dasharray", "5 5")
            shape.set("stroke-width", "2")

    def rule(self, y):
        self.line(f"M{LEFT} {y}H{RIGHT}")

    def bar(self, x, y, width, height, color):
        ET.SubElement(self.g, "rect", x=str(x), y=str(y), width=f"{width:.2f}",
                      height=str(height), rx="4", fill=color)

    def render(self):
        ET.indent(self.root)
        return ET.tostring(self.root, encoding="utf-8") + b"\n"


def cfd():
    # Recompute individual ratios before taking medians. The recorded ratios
    # serve as cross-checks, never as substitutes for the paired step times.
    by_grid = defaultdict(dict)
    with (DATA / "cfd-paired.csv").open(encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            dims = tuple(int(row[k]) for k in ("x", "y", "z"))
            key = (dims, int(row["steps"]))
            pair = int(row["pair"])
            require(pair not in by_grid[key], f"Duplicate pair {pair} for {key}")
            ratios = []
            for time_key, ratio_key in (("overlap_ms_step", "speedup"),
                                        ("inc_scatter_gather_ms_step", "inclusive_speedup")):
                ratio = float(row["single_ms_step"]) / float(row[time_key])
                require(0 < ratio <= 2.5 and math.isclose(ratio, float(row[ratio_key]), rel_tol=1e-9),
                        f"Invalid {ratio_key} at {key}, pair {pair}")
                ratios.append(ratio)
            by_grid[key][pair] = ratios

    rows = []
    for (dims, steps), pairs in sorted(by_grid.items(), key=lambda item: (math.prod(item[0][0]), item[0])):
        count = len(pairs)
        require(set(pairs) == set(range(1, count + 1)), f"Missing pairs for grid {dims}")
        solve, inclusive = (median(values) for values in zip(*pairs.values()))
        grid = " × ".join(map(str, dims)) + ("*" if count == 1 else "")
        rows.append((grid, solve, inclusive, count, steps))
    require(len(rows) == 8 and sorted(r[3] for r in rows) == [1] + [5] * 7, "Review grid counts")
    single_steps = next(r[4] for r in rows if r[3] == 1)
    count = sum(r[3] for r in rows)

    svg = Chart(
        "CFD speedup on three Macs",
        f"{count} paired trials  ·  M5 Max  ·  FP32  ·  Thunderbolt 5 RDMA",
        "Median speedups against one Mac. The first number includes overlapping halo transfers. "
        "The second adds initial field distribution and final collection. "
        + " ".join(f"{grid} cells, {a:.2f}× and {b:.2f}×." for grid, a, b, _, _ in rows),
        816,
    )
    # All bars start at zero. The vertical rule marks parity with the host.
    start, unit = 266, 148
    svg.label(LEFT, 155, "Grid dimensions", 23, SUB)
    for tick, label in enumerate(("0", "1×  One Mac", "2×")):
        svg.label(start + unit * tick, 155, label, 22, ORANGE if tick == 1 else SUB, "middle")
    svg.label(754, 155, "Solve", 24, MINT, "end", True)
    svg.label(RIGHT, 155, "+ I/O", 24, BLUE, "end", True)
    for tick in (0, .5, 1.5, 2, 2.5):
        svg.line(f"M{start + tick * unit:g} 170V641")
    for i, (grid, solve, inclusive, _, _) in enumerate(rows):
        y = 199 + i * 59
        svg.label(LEFT, y + 8, grid, 24)
        svg.bar(start, y - 13, solve * unit, 11, MINT)
        svg.bar(start, y + 2, inclusive * unit, 11, BLUE)
        svg.label(754, y + 9, f"{solve:.2f}×", 26, MINT, "end", True)
        svg.label(RIGHT, y + 9, f"{inclusive:.2f}×", 26, BLUE, "end", True)
    svg.line(f"M{start + unit} 170V641", ORANGE, True)
    svg.rule(652)
    svg.label(LEFT, 689, "Each value is the median of paired ratios (one Mac ÷ three Macs).", 23)
    svg.label(LEFT, 721, "Solve includes halo exchange. I/O adds initial scatter and final gather.", 22, SUB)
    svg.label(LEFT, 753, "Both exclude connection setup, compilation and offline validation.", 22, SUB)
    svg.label(LEFT, 785, f"Five pairs per grid. The starred grid has one {single_steps}-step pair.", 22, VIOLET)
    return svg.render()


def probes():
    data = json.loads((DATA / "probes.json").read_text(encoding="utf-8"))
    latency = data["latency_ms"]
    both = latency["bothEvent"]
    require(0 < both["p50"] <= both["p95"] <= both["p99"] <= 60, "Review latency axis")
    require(both["n"] > 0 and both["n"] == latency["nearEvent"]["n"] == latency["farEvent"]["n"],
            "Unexpected light-event counts")
    settings = (("off", BLUE), ("on", ORANGE))
    for key, _ in settings:
        row = data[key]
        require(0 <= row["over20_83"] <= row["n"] and row["n"] > 0
                and 0 < row["fps"] < math.inf and 0 < row["p99"] <= row["maximum"],
                f"Invalid presentation data for {key}")

    svg = Chart(
        "Light probes and frame pacing",
        "4 × 120 s  ·  120 Hz display  ·  Metal variable rasterization rate",
        "Two runs per setting in off, on, on, off order with a fixed camera. "
        + " ".join(f"Probes {key}, {data[key]['fps']:.2f} FPS, P99 interval {data[key]['p99']:.2f} ms, "
                   f"{data[key]['over20_83']} of {data[key]['n']} intervals over 20.83 ms."
                   for key, _ in settings)
        + f" Across {both['n']} engine events, the first presentation with both grids updated "
          f"took {both['p50']:.2f} ms at P50, {both['p95']:.2f} ms at P95 and {both['p99']:.2f} ms at P99.",
        788,
    )
    svg.label(LEFT, 156, "Probes", 23, SUB)
    svg.label(230, 156, "FPS", 23, SUB, "end")
    svg.label(421, 156, "P99 interval", 23, SUB, "end")
    svg.label(466, 156, "Intervals over 20.83 ms", 23, SUB)
    svg.label(RIGHT, 156, "Count / total", 21, SUB, "end")
    # A common zero-based share scale makes pooled counts comparable even
    # though their denominators differ. Show both counts beside each bar.
    for i, (key, color) in enumerate(settings):
        row = data[key]
        y = 203 + i * 56
        count, total = row["over20_83"], row["n"]
        share = 100 * count / total
        require(0 <= share <= .5, "Review interval share axis")
        svg.label(LEFT, y, key.capitalize(), 27, color, bold=True)
        svg.label(230, y, f"{row['fps']:.2f}", 26, INK, "end")
        svg.label(421, y, f"{row['p99']:.2f} ms", 26, INK, "end")
        svg.bar(466, y - 17, 142, 14, TRACK)
        svg.bar(466, y - 17, 142 * share / .5, 14, color)
        svg.label(712, y, f"{share:.2f}%", 24, color, "end", True)
        svg.label(RIGHT, y, f"{count} / {total:,}", 23, INK, "end")
    svg.label(LEFT, 307, "Two runs per setting leave the frame-rate effect uncertain.", 23, SUB)
    svg.rule(337)

    svg.label(LEFT, 387, "Time to fresh lighting", 31, INK, bold=True)
    svg.label(RIGHT, 385, f"{both['n']} light changes", 23, MINT, "end")
    svg.label(LEFT, 424, "Engine event to first presentation with both probe grids updated.", 23, SUB)
    start, unit = 128, 9.5
    for tick in range(0, 61, 20):
        x = start + unit * tick
        svg.line(f"M{x:g} 450V614")
        svg.label(x, 642, str(tick), 21, SUB, "middle")
    for i, (percentile, color) in enumerate((("p50", MINT), ("p95", BLUE), ("p99", VIOLET))):
        y = 480 + i * 53
        value = both[percentile]
        svg.label(LEFT, y + 8, percentile.upper(), 24, INK, bold=True)
        svg.bar(start, y - 9, unit * value, 18, color)
        svg.label(RIGHT, y + 9, f"{value:.2f} ms", 27, color, "end", True)
    svg.rule(671)
    near, far = (latency[k]["p50"] for k in ("nearlinkRTT", "farlinkRTT"))
    svg.label(LEFT, 713, f"Median request to reply including GPU  ·  near {near:.2f} ms  ·  far {far:.2f} ms", 23)
    svg.label(LEFT, 753, "Event timing excludes external command polling and panel response.", 22, SUB)
    return svg.render()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail on stale or missing SVGs without writing files")
    args = parser.parse_args()
    for filename, image in (("cfd-scaling.svg", cfd()), ("probe-latency.svg", probes())):
        path = DOCS / "assets" / filename
        if args.check:
            if not path.is_file() or path.read_bytes() != image:
                raise SystemExit(f"Regenerate {filename} with python3 Benchmarks/plot_applications.py")
        else:
            path.write_bytes(image)
        print("Checked" if args.check else "Wrote", filename)


if __name__ == "__main__":
    main()
