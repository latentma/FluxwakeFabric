#!/usr/bin/env python3
"""Validate both peers, pool the two orders, and recompute every published statistic."""
import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
from run import matrix

HERE = Path(__file__).resolve().parent
REV = "dc57a4699930bb992b7add01b652207a27971dea"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def load(file, role):
    rows = [json.loads(line) for line in file.read_text().splitlines()]
    require(len(rows) == 24, f"{role}: need 24 runs")
    for i, (r, (order, work, n, wire)) in enumerate(zip(rows, matrix())):
        label = f"{role} row {i+1}"
        require((r["schema"], r["role"], r["order"], r["workload"], r["bytes"],
                 r["transport"], r["warmup"], r["rounds"]) ==
                (1, role, order, work, n, wire, 5, 50), f"{label}: unexpected run")
        if wire == "jaccl":
            require(r["jaccl_revision"] == REV, f"{label}: unexpected JACCL revision")
        if role == "master":
            ns = r["rtt_ns"]
            require(r["validated_rounds"] == 55 and len(ns) == 50 and
                    all(type(x) is int and x > 0 for x in ns), f"{label}: invalid master measurements")
            require(math.isclose(100*n/sum(ns), r["payload_GBps"], rel_tol=1e-9),
                    f"{label}: inconsistent byte accounting")
        elif work == "affine":
            us = r["worker_gpu_us"]
            require(len(us) == 50 and all(math.isfinite(x) and x > 0 for x in us),
                    f"{label}: missing GPU measurements")
    return rows


def summary(master, worker):
    times, gpu = defaultdict(list), defaultdict(list)
    for a, b in zip(load(master, "master"), load(worker, "worker")):
        key = a["workload"], a["bytes"], a["transport"]
        times[key].extend(a["rtt_ns"])
        gpu[key].extend(b.get("worker_gpu_us", []))
    out = []
    for key, ns in times.items():
        work, size, wire = key
        require(len(ns) == 100, "need both orders")
        ms = sorted(t/1e6 for t in ns)
        row = dict(workload=work, bytes=size, transport=wire, count=len(ms),
                   p50_ms=round(ms[49], 6), p99_ms=round(ms[98], 6),
                   max_ms=round(ms[-1], 6), GBps=round(2*size*len(ns)/sum(ns), 6))
        if work == "affine":
            require(len(gpu[key]) == 100, "missing GPU series")
            row["gpu_p50_ms"] = round(sorted(gpu[key])[49]/1000, 6)
        out.append(row)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--master", type=Path, default=HERE / "data/master.jsonl")
    ap.add_argument("--worker", type=Path, default=HERE / "data/worker.jsonl")
    ap.add_argument("--check", action="store_true", help="compare to the included published summary")
    args = ap.parse_args()
    rows = summary(args.master, args.worker)
    if args.check:
        require(rows == json.loads((HERE / "data/summary.json").read_text()), "summary mismatch")
    print(json.dumps(rows, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
