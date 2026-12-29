#!/usr/bin/env python3
"""Draw every measured application RTT, split by transport order. Standard library only."""
import argparse
import json
import sys
from pathlib import Path
from xml.etree import ElementTree as ET

HERE = Path(__file__).resolve().parent
# Use the same schema checks as report.py, including under python -I.
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
from report import load, require


ASSET = HERE.parent / "docs/assets/roundtrip-distribution.svg"
# Time axes are local to each panel. The renderer rejects any out-of-range sample.
PANELS = (
    ("echo", 4096, "4 KiB echo", "µs", (0, 175, 350, 525, 700)),
    ("echo", 1 << 20, "1 MiB echo", "ms", (0, 0.4, 0.8, 1.2, 1.6)),
    ("echo", 64 << 20, "64 MiB echo", "ms", (14, 15, 16, 17, 18)),
    ("affine", 64 << 20, "64 MiB affine", "ms", (15, 16, 17, 18, 19, 20, 21)),
)
PATHS = (
    ("tcp", "TCP", "#abbaff"),
    ("rdma", "Direct RDMA", "#5af2bc"),
    ("jaccl", "JACCL", "#ffb777"),
)
BG, INK, MUTED, GRID = "#071422", "#f1f7ff", "#b5cbe0", "#294359"
LEFT, RIGHT = 210, 672
COLUMNS = (798, 900, 1002)


def render():
    runs = load(HERE / "data/master.jsonl", "master")
    summary = json.loads((HERE / "data/summary.json").read_text())
    samples = {(r["workload"], r["bytes"], r["transport"], r["order"]): r["rtt_ns"]
               for r in runs}
    published = {(r["workload"], r["bytes"], r["transport"]): r for r in summary}
    require(len(samples) == 24 and len(published) == len(summary) == 12, "unexpected cases")

    svg = ET.Element("svg", {
        "xmlns": "http://www.w3.org/2000/svg", "width": "1040", "height": "1014", "viewBox": "0 0 1040 1014",
        "role": "img", "aria-labelledby": "title description",
    })
    ET.SubElement(svg, "title", id="title").text = "Round-trip time for TCP, direct RDMA and JACCL"
    ET.SubElement(svg, "desc", id="description").text = (
        "Four payload tests on two M5 Max Macs connected by Thunderbolt 5. "
        "Each row shows 100 measured round trips, with the TCP-first order above "
        "and JACCL-first order below. Shorter times are farther left. "
        "Each linear axis covers all samples in that panel, including the slowest."
    )
    ET.SubElement(svg, "rect", width="1040", height="1014", rx="24", fill=BG)
    g = ET.SubElement(svg, "g", {"font-family": "Helvetica Neue,Arial,sans-serif"})

    def label(x, y, value, size=20, color=INK, anchor="start", bold=False):
        attrs = {"x": str(x), "y": str(y), "font-size": str(size), "fill": color,
                 "text-anchor": anchor}
        if bold:
            attrs["font-weight"] = "bold"
        ET.SubElement(g, "text", attrs).text = value

    def rule(d):
        ET.SubElement(g, "path", d=d, stroke=GRID, fill="none")

    label(36, 51, "Round-trip latency", 36, bold=True)
    label(1002, 48, "Two M5 Max Macs  ·  Thunderbolt 5", 22, MUTED, "end")
    label(37, 87, "Each dot is one round trip. The upper strip ran TCP first and the lower strip ran JACCL first.",
          21, MUTED)

    for panel, (work, size, title, unit, ticks) in enumerate(PANELS):
        top = 110 + panel * 203
        scale = 1000 if unit == "µs" else 1_000_000
        precision = 2 if unit == "µs" else 3

        def x(value):
            require(ticks[0] <= value <= ticks[-1], f"{title} exceeds its time scale")
            return LEFT + (value - ticks[0]) * (RIGHT - LEFT) / (ticks[-1] - ticks[0])

        rule(f"M36 {top}H1004")
        label(36, top + 33, f"{title}  ·  {unit}", 25, bold=True)
        for col, heading in zip(COLUMNS, ("P50", "P99", "Max")):
            label(col, top + 32, heading, 19, MUTED, "end", True)
        for tick in ticks:
            rule(f"M{x(tick):.2f} {top + 48}v116")
            label(f"{x(tick):.2f}", top + 187, f"{tick:g}", 18, MUTED, "middle")

        for i, (wire, name, color) in enumerate(PATHS):
            y = top + 64 + i * 42
            key = work, size, wire
            orders = [samples[key + (order,)] for order in ("forward", "reverse")]
            ordered = sorted(orders[0] + orders[1])
            stats = [ordered[k] for k in (49, 98, 99)]
            expected = [published[key][k] for k in ("p50_ms", "p99_ms", "max_ms")]
            require(len(ordered) == published[key]["count"] == 100 and
                    [round(n / 1e6, 6) for n in stats] == expected,
                    f"quantile mismatch for {key}")
            label(36, y + 7, name, 22, color, bold=True)
            rule(f"M{LEFT} {y}H{RIGHT}")
            for j, series in enumerate(orders):
                band = ET.SubElement(g, "g", {"fill": color, "fill-opacity": "0.73"})
                # Deterministic jitter separates dots vertically. Time remains exact on x.
                for k, n in enumerate(series):
                    jitter = ((k * 19) % 50 - 24.5) / 5
                    cy = y + (-8 if j == 0 else 8) + jitter
                    ET.SubElement(band, "circle", cx=f"{x(n / scale):.3f}", cy=f"{cy:.1f}", r="2.55")
            for col, n in zip(COLUMNS, stats):
                label(col, y + 7, f"{n / scale:.{precision}f}", 22, INK, "end", col == COLUMNS[0])

    rule("M36 922H1004")
    label(36, 956, "1,200 timed trips  ·  50 per order in each row  ·  P50 and P99 use ranks 50 and 99 of 100.",
          20, MUTED)
    label(36, 987, "Each panel uses its own linear scale. Affine includes the worker’s Metal FP32 kernel.", 20, MUTED)
    require(len(svg.findall(".//circle")) == 1200, "missing RTT samples")
    ET.indent(svg)
    return ET.tostring(svg, encoding="utf-8") + b"\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="fail if the committed SVG is stale")
    args = parser.parse_args()
    output = render()
    if args.check:
        require(ASSET.is_file() and ASSET.read_bytes() == output,
                "latency chart changed. Run python3 Benchmarks/plot_latency.py")
        print("Verified 1,200 RTT samples and 12 sets of P50, P99 and maximum values.")
    else:
        ASSET.write_bytes(output)


if __name__ == "__main__":
    main()
