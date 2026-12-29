#!/usr/bin/env python3
"""Compare reported solver and display outcomes without mixing baselines."""
import argparse
import csv
from pathlib import Path

DOC = Path(__file__).resolve().parents[1] / "docs"


def chart():
    with (DOC / "data/cfd-render.csv").open(encoding="utf-8") as f:
        data = list(csv.DictReader(f))
    rows = {(r["study"], r["z_split"]): r for r in data}
    if len(data) != 19 or len(rows) != len(data):
        raise ValueError("Expected 19 unique configurations")
    for r in data:
        for den, key in [("distributed_ms_step","solve_ratio"), ("inclusive_ms_step","inclusive_ratio")]:
            ratio = float(r["single_ms_step"])/float(r[den])
            if abs(ratio - float(r[key])) > 1e-7:
                raise ValueError("Ratio differs from the matched reference")
        if r["z_split"] != "dynamic" and sum(map(int, r["z_split"].split("/"))) != 192:
            raise ValueError("Wrong layer count")
    out = ['<svg xmlns="http://www.w3.org/2000/svg" width="1120" height="720" viewBox="0 0 1120 720" role="img" aria-labelledby="title desc">',
           '<title id="title">CFD speedup and frame pacing on the same host</title>',
           '<desc id="desc">Selected fixed partitions of a 192 cubed grid. The fastest CFD split also has the lowest displayed frame rate in each scene shown. Speedup is relative to solving on the rendering Mac.</desc>',
           '<rect width="1120" height="720" fill="#0a192b" rx="20"/><g font-family="Helvetica Neue,Arial,sans-serif">']
    white, gray, mint, blue, rule = "#f3f8ff", "#b6c8df", "#62e2d0", "#90bcff", "#263e59"

    def text(x, y, s, size=21, color=white, anchor="start", weight=400):
        out.append(f'<text x="{x}" y="{y}" font-size="{size}" fill="{color}" text-anchor="{anchor}" font-weight="{weight}">{s}</text>')

    def bar(x, y, width, height, color):
        out.append(f'<rect x="{x}" y="{y}" width="{width:.2f}" height="{height}" rx="3" fill="{color}"/>')

    text(42, 57, "The fastest CFD split costs the host frames", 34, weight=700)
    text(42, 98, "192³ grid   /   three M5 Max Macs   /   selected fixed splits   /   same renderer active in each baseline", 20, gray)
    for x, s in [(42,"Host / workers"), (234,"CFD speedup"), (592,"With I/O"), (653,"Presented FPS"), (1076,"P99 gap")]:
        text(x,154,s,20,gray,"end" if x in (592,1076) else "start")
    for group, (mode, name, choices) in enumerate([
        ("raster","Variable-rate rasterization",("48/72/72","32/80/80","16/88/88")),
        ("path-traced","Native path tracing",("48/72/72","16/88/88","8/92/92"))
    ]):
        y = 185 + 210*group
        bar(42,y-10,1034,1,rule)
        text(42,y+26,name,23,white,weight=700)
        for i, split in enumerate(choices):
            r = rows[mode,split]
            if int(r["steps"]) != 1440:
                raise ValueError("Plot fixed rows with two sessions only")
            speed,io,fps,p99 = (float(r[k]) for k in ("solve_ratio","inclusive_ratio","presented_fps","p99_ms"))
            line=y+72+i*46
            text(42,line," / ".join(split.split("/")))
            for x, scale, fill in [(234,speed/2.5,mint),(653,fps/120,blue)]:
                bar(x,line-17,160,17,rule)
                bar(x,line-17,160*scale,17,fill)
            text(482,line,f"{speed:.3f}×",21,mint,"end",700)
            text(592,line,f"{io:.3f}×",21,white,"end")
            text(905,line,f"{fps:.2f}",21,blue,"end",700)
            text(1076,line,f"{p99:.2f} ms",21,white,"end")
    bar(42,593,1034,1,rule)
    text(42,632,"CFD uses a 0–2.5× scale. Display rate uses a 0–120 FPS scale. Each row covers 1,440 steps.",20,gray)
    text(42,668,"Both CFD columns include halo traffic. With I/O adds initial setup, distribution and final collection.",20,gray)
    text(42,699,"FPS and interval P99 describe distributed solve windows only. See the study for window definitions.",19,gray)
    return "\n".join(out + ["</g></svg>", ""])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    dest = DOC / "assets/cfd-render.svg"
    result = chart()
    if args.check:
        if result != dest.read_text(encoding="utf-8"):
            raise SystemExit("Regenerate cfd-render.svg")
    else:
        dest.write_text(result, encoding="utf-8")
