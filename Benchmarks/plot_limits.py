#!/usr/bin/env python3
"""Recompute the paired speedups, native presentation metrics and Pulse data integrity."""
import argparse
import csv
import hashlib
import json
import math
import statistics
import zlib
from pathlib import Path
from xml.sax.saxutils import escape

docs = Path(__file__).resolve().parents[1] / "docs"
data = docs / "data"
median = statistics.median


def read(file):
    with (data / file).open(encoding="utf-8") as fh:
        return list(csv.DictReader(fh))


def require(ok, field):
    if not ok:
        raise ValueError(field)


def samples(vals, expected):
    result = [median(vals), sorted(vals)[math.ceil(.99 * len(vals)) - 1], max(vals)]
    require(all(abs(x-y) < .00003 for x, y in zip(result, expected)), (result, expected))


def check_trace(name):
    payload = json.loads((data / f"live-{name}.json").read_text())
    audit = payload["audit"]
    require(audit["cells"] == 192*192*288 and audit["comparedWords"] == 8*audit["cells"], "grid")
    require(audit["stateBitMismatches"] == 0 and 0 <= audit["maxConservationRel"] < 1e-6, "state")
    for face in ("seam1", "seam2", "periodic"):
        for key in ("FluxBitMismatches", "DensityJumpError", "FluxVsSingleMaxAbs"):
            require(audit[face + key] == 0, face)
    rows = read(f"live-{name}.csv")
    require(len(rows) == 1800, "length")
    frames = []
    for run in ("2", "3", "4"):
        summary = payload["results"][run]
        t = [{k: int(v) if v else None for k, v in r.items()} for r in rows if r["run"] == run]
        require([r["step"] for r in t] == list(range(600)), "sequence")
        for r in t:
            require(r["target_ns"] == r["step"]*10**9//60 and
                    r["target_ns"] <= r["start_ns"] <= r["solved_ns"] <= r["ready_ns"] <= r["posted_ns"], "order")
        for key, field in [("solved", "solve"), ("ready", "field"), ("posted", "submit")]:
            samples([(r[key+"_ns"]-r["start_ns"])/1e6 for r in t], summary[field])
        for key, col in [("start", "fieldMiss"), ("target", "slotMiss")]:
            require(sum((r["ready_ns"]-r[key+"_ns"])*60 > 1e9 for r in t) == summary[col], col)
        require(abs(599e9/(t[-1]["ready_ns"]-t[0]["ready_ns"])-summary["stepsPerSecond"]) < .00001, "updates")
        if run == "3":
            require(all(r["shown_ns"] is None for r in t), "capture only")
            continue
        shown = [r["shown_ns"] for r in t]
        require(len(shown) == summary["shown"] == 600 and all(shown), "missing frame")
        gaps = [(b-a)/1e6 for a, b in zip(shown, shown[1:])]
        require(min(gaps) > 0 and sum(v > 1000/48 for v in gaps) == summary["over20"], "frame gaps")
        require(abs(599e9/(shown[-1]-shown[0])-summary["fps"]) < .0001, "fps")
        samples(gaps, summary["gaps"])
        samples([(r["gpu_end_ns"]-r["gpu_start_ns"])/1e6 for r in t], summary["gpu"])
        samples([(r["shown_ns"]-r["start_ns"])/1e6 for r in t], summary["age"])
        frames.append([v-shown[0] for v in shown])
    require(sum(v <= frames[1][-1] for v in frames[0]) == 446, "replay counter")


def check_volume():
    meta = json.loads((data / "pulse.json").read_text())
    raw = (data / "pulse.bin").read_bytes()
    require(hashlib.sha256(raw).hexdigest() == meta["sha256"], "volume digest")
    step = 48 * 48 * 72
    require(meta["shape"] == [48, 48, 72] and meta["steps"] == [1+round(i*599/100) for i in range(101)], "volume keys")
    field = bytearray(zlib.decompress(raw))
    require(len(field) == 101*step, "volume length")
    for _ in range(2):
        for i in range(step, len(field)):
            field[i] = (field[i] + field[i-step]) % 256
    require(hashlib.sha256(field).hexdigest() == meta["decodedSha256"], "decoded field")


def results():
    rows = read("cfd-scale.csv")
    require(len(rows) == 16, "number of CFD pairs")
    cases = []
    for name in ("window1", "cube384-01", "large-01", "tower-01", "giant-01", "giant-02"):
        t = [r for r in rows if r["dataset"] == name]
        pilot = name == "window1"
        require([int(r["pair"]) for r in t] == ([1] if pilot else [1, 2, 3]), "pairing")
        for r in t:
            require(int(r["steps"]) == (6 if pilot else 24), "time horizon")
            require(int(r["comparedWords"]) == math.prod(int(r[k]) for k in ("nx","ny","nz"))*8, "words")
            require(all(float(v) == 0 for k, v in r.items() if k.endswith(("Mismatches","JumpError"))), "state")
            require(0 <= float(r["maxConservationRel"]) < 1e-6 and
                    0 < float(r["overlap_ms"]) <= float(r["inclusive_ms"]), "solver")
        factors = [median(float(r["baseline_ms"])/float(r[f+"_ms"]) for r in t) for f in ("overlap","inclusive")]
        print(name, *[round(f, 4) for f in factors])
        if not pilot and name != "giant-01":
            cases.append((" × ".join(t[0][k] for k in ("nx","ny","nz")), *factors))
    rows = read("sweep.csv")
    horizons = [16, 128, 1024, 4096, 8192]
    require([(int(r["steps"]), int(r["trial"])) for r in rows] == [(n, i) for n in horizons for i in range(-2,10)], "RK4")
    for r in rows:
        require(int(r["cases"]) == 786432 and int(r["bytes"]) == 16 << 20 and
                int(r["checked_bytes"]) == 12 << 20 and 0 <= float(r["max_abs_error"]) < .001, "round")
        require(r["first"] == ("single" if int(r["trial"])%2 == 0 else "cluster"), "order")
    sweeps = []
    for n in horizons:
        t = [r for r in rows if int(r["steps"]) == n and int(r["trial"]) >= 0]
        times = [median(float(r[k+"_ns"]) for r in t)/1e6 for k in ("single","cluster")]
        speed = median(float(r["single_ns"])/float(r["cluster_ns"]) for r in t)
        sweeps.append((n, *times, speed))
    return cases, sweeps


def chart():
    cases, sweeps = results()
    svg = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1130 905" role="img" aria-labelledby="t d">',
           '<title id="t">How much work pays for the transfer?</title>',
           '<desc id="d">Three Mac scaling with and without CFD state transfers, and an independent RK4 sweep at fixed payload.</desc>',
           '<rect width="1130" height="905" fill="#091626" rx="20"/>',
           '<g font-family="Arial, Helvetica, sans-serif" style="font-variant-numeric:tabular-nums">']
    ink, gray, mint, blue, amber = "#eff6ff", "#a6b7cf", "#66ebc7", "#83bcff", "#ffba78"

    def text(x, y, val, size=22, fill=ink, right=False, bold=False):
        anchor = "end" if right else "start"
        svg.append(f'<text x="{x}" y="{y}" font-size="{size}" fill="{fill}" text-anchor="{anchor}" font-weight="{700 if bold else 400}">{escape(str(val))}</text>')

    def rect(x, y, w, h, color):
        svg.append(f'<rect x="{x}" y="{y}" width="{w:.2f}" height="{h}" fill="{color}" rx="2"/>')

    text(42, 59, "How much work pays for the transfer?", 36, bold=True)
    text(42, 103, "Three M5 Max Macs vs one host GPU   /   Median of matched speedup ratios", 23, gray)
    text(42, 168, "CFD   ·   24 coupled steps", 27, bold=True)
    text(882, 168, "Solve", 22, mint, True)
    text(1080, 168, "With transfers", 22, blue, True)
    for i, (name, core, all_in) in enumerate(cases):
        y = 221+i*58
        text(42, y, name)
        rect(325, y-21, 133*core, 12, mint)
        rect(325, y-6, 133*all_in, 12, blue)
        text(882, y, f"{core:.2f}×", 24, mint, True, True)
        text(1080, y, f"{all_in:.2f}×", 24, blue, True, True)
    rect(458, 185, 2, 229, gray)
    text(42, 448, "Both bars include halo traffic. Blue adds the initial scatter and final gather.", 21, gray)
    rect(42, 481, 1038, 1, "#2c4359")
    text(42, 537, "RK4   ·   786,432 cases", 27, bold=True)
    text(732, 537, "One Mac", 22, gray, True)
    text(913, 537, "Three Macs", 22, gray, True)
    text(1080, 537, "Speedup", 22, gray, True)
    for i, (n, a, b, ratio) in enumerate(sweeps):
        y = 593+48*i
        fill = mint if ratio >= 1 else amber
        text(42, y, f"{n:,} steps")
        rect(325, y-16, 133*ratio, 15, fill)
        text(732, y, f"{a:.3f} ms", 22, gray, True)
        text(913, y, f"{b:.3f} ms", 22, ink, True)
        text(1080, y, f"{ratio:.2f}×", 23, fill, True, True)
    rect(458, 552, 2, 244, gray)
    text(42, 841, "Each sweep moves 16 MiB across two links. The vertical line marks parity with one GPU.", 21, gray)
    text(42, 875, "The two time columns are separate medians. Speedups use the individual pairs.", 20, gray)
    return "\n".join(svg+["</g></svg>"])+"\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    check_trace("match")
    check_trace("timed")
    check_volume()
    dest = docs / "assets" / "scale.svg"
    content = chart()
    if parser.parse_args().check:
        require(content == dest.read_text(), "regenerate scale.svg")
    else:
        dest.write_text(content)
