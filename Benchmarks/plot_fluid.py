#!/usr/bin/env python3
"""Validate the headless acoustic measurements and render the chart and result table."""
import argparse
import csv
import math
import re
from pathlib import Path
from xml.etree import ElementTree as ET

BASE = Path(__file__).resolve().parent
DATA = BASE / "data/fluid.csv"
FIG = BASE.parent / "docs/assets/fluid.svg"
NOTES = BASE.parent / "docs/fluid-results.md"
LAYOUTS = [(1, "Local"), (2, "TCP"), (2, "RDMA"), (3, "TCP"), (3, "RDMA")]
GRIDS = (192, 288, 384)
N = 360
COLORS = {"Local": "#d7e7fc", "TCP": "#afbaff", "RDMA": "#5af2bc"}
SUB, INK, LINE = "#adc4dc", "#f1f7ff", "#2c425a"


def require(test, message):
    if not test:
        raise ValueError(message)


def measurements():
    with DATA.open(encoding="utf-8", newline="") as f:
        reader = csv.DictReader(f)
        rows = list(reader)
    expected = [(n, m, t) for n in GRIDS for m, t in LAYOUTS]
    require(len(rows) == len(expected), "expected 15 runs")
    result = []
    for i, (r, (n, m, path)) in enumerate(zip(rows, expected), 2):
        error = f"invalid measurement on line {i}"
        cells = n*n*(n*3//2)
        require(None not in r and r["path"] == path, error)
        require([int(r[k]) for k in ("nx", "ny", "nz", "cells", "macs", "steps")] ==
                [n, n, n*3//2, cells, m, N], error)
        durations = sorted(map(int, r["step_ns"].split()))
        require(len(durations) == N and durations[0] > 0, error)
        gap = int(r["between_steps_ns"])
        elapsed = sum(durations) + gap
        require(gap >= 0 and elapsed == int(r["elapsed_ns"]), error)
        hz = N * 1e9 / elapsed
        require(float(r["updates_per_s"]) == round(hz, 6), error)
        # Nearest rank uses one-based samples 180 and 357 for 360 observations.
        p50, p99 = (durations[math.ceil(N*p/100)-1] for p in (50, 99))
        slow = sum(ns*60 > 1_000_000_000 for ns in durations)
        require([int(r[k]) for k in ("p50_ns", "p99_ns", "max_ns", "over_60hz_period")] ==
                [p50, p99, durations[-1], slow], error)
        require(int(r["interfaces"]) == (0 if m == 1 else m) and
                int(r["replay_bytes"]) == cells*16 and int(r["mismatches"]) == 0, error)
        drift = tuple(float(r[k]) for k in ("pressure_drift", "energy_drift"))
        require(all(0 <= x < 1e-6 for x in drift), error)
        digest = r["state_sha256"]
        require(re.fullmatch(r"[0-9a-f]{64}", digest), error)
        if m == 1:
            solo, reference, baseline = elapsed, digest, drift
        require((digest, drift) == (reference, baseline), f"{error} vs local replay")
        result.append(dict(width=n, count=cells, macs=m, path=path, rate=hz,
                           ratio=solo/elapsed, median=p50/1e6, p99=p99/1e6, worst=durations[-1]/1e6,
                           misses=slow, pressure=drift[0], energy=drift[1]))
    return result


def figure(rows):
    root = ET.Element("svg", {
        "xmlns": "http://www.w3.org/2000/svg", "viewBox": "0 0 1080 1056",
        "role": "img", "aria-labelledby": "title desc",
    })
    ET.SubElement(root, "title", id="title").text = "Headless 3D acoustic solver on one, two and three Macs"
    ET.SubElement(root, "desc", id="desc").text = (
        "Each group compares throughput with one Mac at the same grid size. "
        "A vertical line marks equal speed. The table includes full updates per second, "
        "99th percentile step time in milliseconds and steps longer than one 60 Hz period."
    )
    ET.SubElement(root, "rect", width="1080", height="1056", rx="26", fill="#071422")
    g = ET.SubElement(root, "g", {"font-family": "Helvetica Neue,Arial,sans-serif"})

    def label(x, y, text, size=22, color=INK, anchor="start", bold=False):
        attrs = {"x": str(x), "y": str(y), "fill": color, "font-size": str(size),
                 "text-anchor": anchor}
        if bold:
            attrs["font-weight"] = "bold"
        ET.SubElement(g, "text", attrs).text = text

    def line(d, color=LINE):
        ET.SubElement(g, "path", d=d, fill="none", stroke=color)

    label(36, 56, "Coupled 3D acoustics", 37, bold=True)
    label(1044, 53, "HEADLESS   /   METAL FP32", 19, "#5af2bc", "end", True)
    label(36, 94, "Each row covers 360 steps. Bars compare update rate against one Mac on the same grid.", 22, SUB)
    for index, n in enumerate(GRIDS):
        top = 120 + 280*index
        line(f"M36 {top}H1044")
        group = [r for r in rows if r["width"] == n]
        label(36, top+38, f"{n} × {n} × {n*3//2}", 24, bold=True)
        label(242, top+38, f"{group[0]['count']:,} cells", 20, SUB)
        for x, text in [(653, "Ratio"), (792, "Updates/s"), (908, "P99 ms"), (1044, ">1/60 s")]:
            label(x, top+38, text, 19, SUB, "end", True)
        for x, text in [(226, "0×"), (394, "1×"), (562, "2×")]:
            label(x, top+68, text, 17, SUB, "middle")
        for j, r in enumerate(group):
            y = top+93+39*j
            color = COLORS[r["path"]]
            require(0 < r["ratio"] <= 2, "adjust the chart range")
            name = "1 Mac" if r["macs"] == 1 else f"{r['macs']} Macs · {r['path']}"
            label(36, y+7, name, 21, color, bold=True)
            for length, fill in ((336, "#172b41"), (168*r["ratio"], color)):
                ET.SubElement(g, "rect", x="226", y=str(y-8), width=f"{length:.3f}",
                              height="16", rx="4", fill=fill)
            label(653, y+7, f"{r['ratio']:.2f}×", 22, color, "end", True)
            label(792, y+7, f"{r['rate']:.2f}", 22, INK, "end")
            label(908, y+7, f"{r['p99']:.2f}", 22, INK, "end")
            label(1044, y+7, str(r["misses"]), 22, "#ffb777" if r["misses"] else SUB, "end")
        ET.SubElement(g, "path", d=f"M394 {top+76}v190", stroke="#071422", **{"stroke-width":"4"})
        line(f"M394 {top+76}v190", "#d6ebfc")
    line("M36 960H1044")
    label(36, 997, "The last column counts steps over 1/60 s, including the time to merge the preview.", 21, SUB)
    label(36, 1030, "No frames were displayed. One run per setting, including the first step.", 21, SUB)
    ET.indent(root)
    return ET.tostring(root, encoding="utf-8") + b"\n"


def table(rows):
    content = [
        "| Grid | Macs | Path | Updates/s | vs one Mac | P50 ms | P99 ms | Max ms | Over 1/60 s |",
        "| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for r in rows:
        n = r["width"]
        content.append(f"| {n} × {n} × {n*3//2} | {r['macs']} | {r['path']} | {r['rate']:.2f} "
                       f"| {r['ratio']:.3f}× | {r['median']:.3f} | {r['p99']:.3f} | "
                       f"{r['worst']:.3f} | {r['misses']} |")
    content.extend(["", "### Final-state replay", "",
                    "| Grid cells | Bytes compared per run | Pressure drift | Energy drift |",
                    "| ---: | ---: | ---: | ---: |"])
    for r in rows[::len(LAYOUTS)]:
        content.append(f"| {r['count']:,} | {r['count']*16:,} | {r['pressure']:.5e} | {r['energy']:.5e} |")
    return "\n".join(content)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="verify the chart and tables without writing")
    args = parser.parse_args()
    rows = measurements()
    doc = NOTES.read_text(encoding="utf-8")
    left, right = "<!-- fluid:start -->", "<!-- fluid:end -->"
    require(doc.count(left) == doc.count(right) == 1 and doc.index(left) < doc.index(right),
            "missing table markers")
    doc = doc.split(left)[0] + left + "\n\n" + table(rows) + "\n\n" + right + doc.split(right)[1]
    for f, data in [(FIG, figure(rows)), (NOTES, doc.encode("utf-8"))]:
        if args.check:
            require(f.is_file() and f.read_bytes() == data,
                    f"stale {f.name}. Run python3 Benchmarks/plot_fluid.py")
        else:
            f.write_bytes(data)
    print(f"Verified {len(rows)} runs, {N*len(rows):,} step intervals and three matching state groups.")


if __name__ == "__main__":
    main()
