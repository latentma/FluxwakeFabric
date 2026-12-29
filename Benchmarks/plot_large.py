#!/usr/bin/env python3
"""Audit the multi-GiB affine records, then render the payload and registration chart."""
import argparse
import csv
import math
from pathlib import Path
from statistics import median

DOC = Path(__file__).resolve().parents[1] / "docs"
MIB, GIB = 1 << 20, 1 << 30
CHUNK, SLAB, WINDOW = 4 * MIB, 12 * MIB, 192 * MIB
SIZES = (GIB + 2, 2*GIB + 1, 4*GIB + 3, 6*GIB + 1)


def require(ok, detail):
    if not ok:
        raise ValueError(detail)


def per_size(kind):
    groups = {n: [] for n in SIZES}
    with (DOC / "data" / f"large-{kind}.csv").open(encoding="utf-8", newline="") as f:
        for r in csv.DictReader(f):
            row = {k: v if k in ("role", "padding") else float(v) if k.endswith("_ms") else int(v)
                   for k, v in r.items()}
            groups[row["bytes"]].append(row)
    return groups


def measure():
    trials, endpoints, events = [per_size(s) for s in ("rounds", "resources", "switches")]
    results = []
    for n in SIZES:
        windows = (n + WINDOW - 1) // WINDOW
        chunks = (n + CHUNK - 1) // CHUNK
        rows = trials[n]
        require([r["round"] for r in rows] == [0, 1, 2], "expected all three rounds")
        for r in rows:
            require((r["fp32_checked"], r["tail_checked"]) == divmod(n, 4), "unverified bytes")
            require(r["mismatches"] == 0 and r["padding"] == "ok", "payload error")
            require(all(math.isfinite(v) and v > 0 for k, v in r.items() if k.endswith("_ms")), "timing")
        phases = 2*len(rows)
        require(sorted(ep["role"] for ep in endpoints[n]) == ["master", "worker"], "missing peer")
        for ep in endpoints[n]:
            page = ep["page_bytes"]
            require(ep["buffer_capacity_bytes"] == ((n+page-1)//page)*page, "capacity")
            require(ep["registered_payload_bytes"] == 2*SLAB and ep["max_mr_size"] >= SLAB, "registration")
            require(tuple(ep[k] for k in ("pd","cq","qp","payload_mrs","header_mrs")) == (1,1,1,2,1), "reuse")
            require(ep["batches"] == ep["gpu_copies"] == phases*((n+SLAB-1)//SLAB), "batches")
            require(ep["epochs"] == phases*windows, "epoch count")
        expected = {(role, int((role == "master") == (p % 2 == 0)), p, p*windows+i+1, i*(WINDOW//CHUNK))
                    for role in ("master", "worker") for p in range(phases) for i in range(1, windows)}
        for r in events[n]:
            expected.remove(tuple(r[k] for k in ("role", "tx", "phase", "epoch", "first_chunk")))
            require(r["elapsed_ns"] > 0, "invalid switch duration")
        require(not expected, "missing peer or window")
        tx = sorted(r["elapsed_ns"]/1e6 for r in events[n] if r["tx"])
        times = [r["rtt_ms"] for r in rows]
        rate = (n*phases)/(sum(times)*1e6)
        print(f"{n} B   chunks {chunks}   windows {windows}   RTT {median(times):.4f} ms   "
              f"{rate:.3f} GB/s   switches {len(tx)}   TX median {median(tx):.4f} ms   "
              f"TX P99 {tx[math.ceil(.99*len(tx))-1]:.4f} ms")
        results.append((n, chunks, windows, median(times), rate))
    print("sent and returned", sum(SIZES)*6, "B, paired switches", sum(map(len, events.values()))//2)
    return results


def chart(data):
    svg = ['<svg xmlns="http://www.w3.org/2000/svg" width="1120" height="694" viewBox="0 0 1120 694" role="img" aria-labelledby="title desc">',
           '<title id="title">Multi-GiB transfers with a fixed registration footprint</title>',
           '<desc id="desc">One input per round trip, split into four MiB chunks. Two twelve MiB registered slabs per Mac serve every size. Full local matrices grow with payload size.</desc>',
           '<rect width="1120" height="694" rx="19" fill="#09182a"/><g font-family="Helvetica Neue,Arial,sans-serif">']
    mint, blue, white, gray, line = "#63e2d0", "#8cc5ff", "#f3f7fd", "#b1c3db", "#2b415a"

    def text(x, y, s, size=21, fill=white, anchor="start", weight=400):
        svg.append(f'<text x="{x}" y="{y}" font-size="{size}" fill="{fill}" font-weight="{weight}" text-anchor="{anchor}">{s}</text>')

    def rect(x, y, w, h, color, rad=4):
        svg.append(f'<rect x="{x}" y="{y}" width="{w:.2f}" height="{h}" rx="{rad}" fill="{color}"/>')

    text(42,55,"How a multi-GiB buffer crosses one cable",34,weight=700)
    text(42,94,"Two M5 Max Macs   /   Metal FP32 round trip   /   three rounds per size, including the first",20,gray)
    for i, (top, bottom) in enumerate([("4 MiB", "payload chunk"),("2 × 12 MiB", "registered per peer"),("192 MiB", "logical window"),("6 GiB + 1 B", "largest input tested")]):
        x = 42 + 265*i
        rect(x,126,239,100,"#122943",9)
        text(x+18,168,top,27,mint if i==1 else blue,weight=700)
        text(x+18,201,bottom,19,white)
    text(42,281,"Input, one way",19,gray)
    text(250,281,"Median round trip",19,gray)
    for x, h in [(791,"Chunks"),(934,"Windows"),(1076,"GB/s")]:
        text(x,281,h,19,gray,"end")
    for i,(n,chunks,windows,rtt,rate) in enumerate(data):
        y=331+61*i
        rect(42,y-34,1034,1,line,0)
        text(42,y,f"{n//GIB} GiB + {n%GIB} B",21,white)
        w = rtt/2000 * 346
        rect(250,y-18,w,20,mint)
        text(round(262+w),y,f"{rtt:,.1f} ms",20,white)
        text(791,y,f"{chunks:,}",21,white,"end")
        text(934,y,windows,21,white,"end")
        text(1076,y,f"{rate:.3f}",23,blue,"end",700)
    rect(42,548,1034,1,line,0)
    text(42,592,"Only the registered payload stays at 24 MiB per Mac.",24,mint,weight=700)
    text(42,631,"Both Macs still allocate local matrices. GPU blits move each batch to or from the registered slabs.",20,gray)
    text(42,664,"GB/s counts both directions over total RTT. Chunks and windows count one direction per round.",20,gray)
    return "\n".join(svg + ["</g></svg>", ""])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    opts = parser.parse_args()
    target = DOC / "assets" / "large-transfers.svg"
    result = chart(measure())
    if opts.check:
        require(target.read_text(encoding="utf-8") == result, "regenerate the large transfer chart")
    else:
        target.write_text(result, encoding="utf-8")
