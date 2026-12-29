#!/usr/bin/env python3
"""Check the two-Mac observations and draw the task and snapshot figures."""
import argparse
import csv
import math
from collections import defaultdict
from html import escape
from pathlib import Path
from statistics import median

DOC = Path(__file__).resolve().parents[1] / "docs"
PATTERNS = ("serial", "pair", "resident", "final", "every6", "every1", "prefix", "syncCopy", "pipeline")
PERIOD = dict(final=24, every6=6, every1=1, prefix=1, syncCopy=1, pipeline=1)
BLUE, TEAL, VIOLET, ORANGE = "#83baff", "#60e3cc", "#c5a5ff", "#ffb578"
WHITE, GRAY, LINE = "#eef6ff", "#adbed6", "#2b435b"


def require(ok, detail):
    if not ok:
        raise ValueError(detail)


def read(name):
    with (DOC / "data" / ("mpm-" + name + ".csv")).open(encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            result = {k: v if k in ("pattern", "node") else float(v) for k, v in row.items()}
            require(all(math.isfinite(v) for v in result.values() if isinstance(v, float)), "nonfinite field")
            yield result


def group(name):
    out = defaultdict(list)
    for r in read(name):
        out[r["budget"], r["block"], r["pattern"]].append(r)
    return out


def measure():
    trials, records, events = [group(s) for s in ("runs", "solves", "transfers")]
    budgets = sorted({int(k[0]) for k in trials})
    blocks = range(6)
    keys = {(n, b, key) for n in budgets for key in PATTERNS for b in blocks}
    require(budgets == [500000, 1100000, 2200000] and set(trials) == set(records) == keys, "study matrix")
    require(set(events) == {k for k in keys if k[2] in PERIOD}, "missing snapshot run")
    all_metrics = []
    for n in budgets:
        rows = {k: [] for k in PATTERNS}
        wire = defaultdict(float)
        overlap = defaultdict(float)
        calls = defaultdict(list)
        mass_error, sim_time = [], []
        count = trials[n, 0, "pair"][0]["particles"]
        for b in blocks:
            for pattern in PATTERNS:
                key = (n, b, pattern)
                trial, = trials[key]
                pos = int(trial["order"]) - 9 * b - 1
                require(0 <= pos < 9 and PATTERNS[(2*(b//2) + (8-pos if b % 2 else pos)) % 9] == pattern, key)
                require(trial["particles"] == count and trial["host_ms"] > 0, key)
                rows[pattern].append(trial["host_ms"])
                nodes = ["host", "host"] if pattern == "serial" else ["host", "worker"] if pattern == "pair" else ["worker"]
                require(sorted(r["node"] for r in records[key]) == nodes, key)
                for r in records[key]:
                    require(r["steps"] == 336 and r["frames"] == 24 and r["particles"] == count, key)
                    require(0 < r["positive_mass"] <= count and min(r["initial_kg"], r["final_kg"], r["sim_ms"]) > 0, key)
                    require(0 < r["gpu_ms"] <= r["wall_ms"], key)
                    mass_error.append(abs(r["final_kg"] - r["initial_kg"]) / r["initial_kg"])
                    sim_time.append(r["sim_ms"])
                moves = events.get(key, [])
                step = PERIOD.get(pattern, 25)
                require([r["frame"] for r in moves] == list(range(step, 25, step)), key)
                require(sum(r["bytes"] for r in moves) == trial["payload_bytes"], key)
                prev_end = -1
                for r in moves:
                    require(r["bytes"] == (65536 if pattern == "prefix" else 16 * count), key)
                    require(r["rx_crc32"] == r["tx_crc32"] and 0 <= r["rx_crc32"] < 2**32, key)
                    s, e = r["send_start_ms"], r["send_end_ms"]
                    require(prev_end <= s < e and 0 <= r["gpu_start_ms"] < r["gpu_end_ms"] <= s, key)
                    prev_end = e
                    require((r["blit_ms"] > 0) == (pattern in ("pipeline", "syncCopy")), key)
                    if step == 1:
                        actual = sum(max(0, min(e, g["gpu_end_ms"]) - max(s, g["gpu_start_ms"])) for g in moves)
                        require(abs(r["overlap_ms"] - actual) < 0.000005, key)
                    if pattern != "pipeline":
                        require(r["overlap_ms"] == 0, key)
                    overlap[pattern] += r["overlap_ms"]
                    wire[pattern] += e-s
                    calls[pattern].append(e-s)
        stats = {name: median(v) for name, v in rows.items()}
        stats.update(particles=int(count), budget=n,
                     speedup=stats["serial"] / stats["pair"],
                     fraction=overlap["pipeline"] / wire["pipeline"],
                     saved=1 - stats["pipeline"] / stats["syncCopy"],
                     send=median(calls["every1"]), max_mass_error=max(mass_error),
                     min_sim_ms=min(sim_time), max_sim_ms=max(sim_time))
        all_metrics.append(stats)
        print(int(count), "particles", " ".join(f"{k}={v:.6g}" for k, v in stats.items() if k != "particles"))
    print("trials", len(trials), "solves", sum(map(len, records.values())),
          "snapshots", sum(map(len, events.values())),
          "payload bytes", int(sum(v[0]["payload_bytes"] for v in trials.values())))
    return all_metrics, events


class Figure:
    def __init__(self, h, title, desc):
        self.elements = [
            f'<svg xmlns="http://www.w3.org/2000/svg" width="1120" height="{h}" viewBox="0 0 1120 {h}" role="img" aria-labelledby="title desc">',
            f'<title id="title">{escape(title)}</title><desc id="desc">{escape(desc)}</desc>',
            '<g font-family="Helvetica Neue,Arial,sans-serif">',
            f'<rect width="1120" height="{h}" rx="19" fill="#0b182a"/>']
        self.text(42, 56, title, 34, WHITE, bold=True)

    def text(self, x, y, label, size=20, color=WHITE, anchor="start", bold=False):
        self.elements.append(f'<text x="{x:.2f}" y="{y}" fill="{color}" font-weight="{700 if bold else 400}" font-size="{size}" text-anchor="{anchor}">{escape(str(label))}</text>')

    def bar(self, x, y, w, h, color):
        if w > 0:
            self.elements.append(f'<rect x="{x:.2f}" y="{y}" width="{w:.2f}" height="{h}" rx="{min(5, h/2)}" fill="{color}"/>')

    def save(self, name, check):
        target = DOC / "assets" / (name + ".svg")
        data = "\n".join(self.elements + ["</g></svg>", ""])
        if check:
            require(target.read_text(encoding="utf-8") == data, "regenerate " + name)
        else:
            target.write_text(data, encoding="utf-8")


def tasks(stats, check):
    fig = Figure(614, "Two independent MLS-MPM jobs", "Elapsed time to finish two complete simulations. One Mac runs twice or two Macs run concurrently. Lower is better.")
    fig.text(42, 93, "Median time to finish both jobs  /  6 trials per bar  /  336 substeps per job", 21, GRAY)
    for x, label, color in [(42, "One Mac, sequential", BLUE), (362, "Two Macs, concurrent", TEAL)]:
        fig.bar(x, 128, 22, 16, color)
        fig.text(x+36, 144, label, 21)
    fig.text(1074, 144, "Throughput gain", 19, GRAY, "end")
    scale = 570 / max(max(x["serial"],x["pair"]) for x in stats)
    for i, row in enumerate(stats):
        y = 201 + i*119
        fig.bar(42, y-22, 1032, 1, LINE)
        fig.text(42, y+22, f'{row["particles"]:,}', 25, bold=True)
        fig.text(42, y+49, "particles per job", 18, GRAY)
        for dy, name, color in [(0,"serial",BLUE), (38,"pair",TEAL)]:
            w = scale*row[name]
            fig.bar(252,y+dy,w,24,color)
            fig.text(264+w,y+dy+20,f'{row[name]/1000:.3f} s',20)
        fig.text(1074, y+42, f'{row["speedup"]:.2f}×', 32, TEAL, "end", True)
    fig.bar(42, 539, 1032, 1, LINE)
    fig.text(42, 582, "Two M5 Max Macs  /  identical preset  /  control and completion only  /  no particle snapshots", 20, GRAY)
    fig.save("mpm-tasks",check)


def timeline(stats, events, check):
    row = stats[1]
    fig = Figure(680, "When does the next GPU frame start?", "First measured block, first output boundary. The next GPU frame begins during a send on a separate network queue. The bottom line summarizes all six runs per mode.")
    fig.text(42, 94, f'{row["particles"]:,} particles  /  {row["particles"]*16/1e6:.2f} MB per snapshot  /  first trial of each mode',21,GRAY)
    fig.text(42, 134, "Worker clock in ms, aligned to the end of GPU frame 1. The view clips the two GPU frames.",19,GRAY)
    left, right = 250, 1060
    def pos(t):
        return left + (right-left)*(t+1)/7
    for i in range(-1,7):
        fig.bar(pos(i), 196, 1, 300, LINE)
        fig.text(pos(i), 181, str(i), 18, GRAY, "middle")
    for i, (key, title) in enumerate([("syncCopy","Wait for send"),("pipeline","Pipeline")]):
        first, second = events[row["budget"],0,key][:2]
        ref = first["gpu_end_ms"]
        y = 205 + i*158
        fig.text(42, y+20, title,23,WHITE,bold=True)
        fig.text(42,y+60,"Solver GPU",19,BLUE)
        fig.text(42,y+103,"RDMA call",19,TEAL)
        for r in (first, second):
            x0, x1 = max(-1,r["gpu_start_ms"]-ref),min(6,r["gpu_end_ms"]-ref)
            fig.bar(pos(x0),y+39,pos(x1)-pos(x0),28,BLUE)
            fig.text((pos(x0)+pos(x1))/2,y+60,f'Frame {int(r["frame"])}',18,"#071526","middle",True)
        a,b = first["send_start_ms"]-ref, first["send_end_ms"]-ref
        require(0 <= a < b <= 6 and second["gpu_start_ms"]-ref < 5, "trace exceeds plot extent")
        fig.bar(pos(a),y+82,pos(b)-pos(a),28,TEAL)
        fig.text((pos(a)+pos(b))/2,y+103,f'{b-a:.2f} ms',18,"#071526","middle",True)
        fig.text(right,y+20,f'Frame 2 starts at +{second["gpu_start_ms"]-ref:.2f} ms',19,GRAY,"end")
    fig.bar(42,521,1032,1,LINE)
    fig.text(42,565,f'{row["fraction"]:.1%} overlap',28,TEAL,bold=True)
    fig.text(42,599,"Send-call time inside solver GPU intervals",19,GRAY)
    fig.text(565,565,f'{row["saved"]:.1%} less elapsed time',28,VIOLET,bold=True)
    fig.text(565,599,f'Median job time from {row["syncCopy"]:.1f} to {row["pipeline"]:.1f} ms',19,GRAY)
    fig.text(42,645,"6 trials per mode  /  24 snapshots each  /  same two snapshot buffers and GPU copies",19,GRAY)
    fig.save("mpm-pipeline",check)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail if a tracked chart differs")
    check = parser.parse_args().check
    results, calls = measure()
    tasks(results, check)
    timeline(results, calls, check)
