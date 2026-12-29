"""Recompute the published 60 Hz offscreen windows using relative clocks."""
import csv
import math
from pathlib import Path
from collections import defaultdict


def check():
    groups = defaultdict(list)
    with (Path(__file__).parent / "data/fluid-trace.csv").open() as f:
        for row in csv.DictReader(f):
            v = {k: int(value) for k, value in row.items()}
            groups[v["size"], v["macs"]].append(v)
    expected = {
        (384, 1): ("12.140", "13.453", 2),
        (384, 3): ("13.288", "15.939", 3),
        (192, 3): ("10.558", "13.368", 0),
    }
    if set(groups) != set(expected):
        raise ValueError("Unexpected test matrix")
    for key, rows in groups.items():
        if len(rows) != 600 or rows[0]["start_ns"] != 0:
            raise ValueError("Incomplete window")
        last = 0
        for i, row in enumerate(rows, 1):
            if not (row["step"] == i and row["start_ns"] >= last and
                    0 < row["field_ns"] <= row["complete_ns"] and row["trace_gpu_ns"] > 0):
                raise ValueError(f"Invalid timing for {key} step {i}")
            last = row["start_ns"] + row["complete_ns"]
        times = sorted(r["complete_ns"] for r in rows)
        stats = tuple(format(times[math.ceil(p*len(rows))-1]/1e6, ".3f") for p in (.50, .99))
        late = sum(t*60 > 1_000_000_000 for t in times)
        if (*stats, late) != expected[key]:
            raise ValueError(f"Mismatch for {key}")
        print(key, f"offscreen {len(times)*1e9/last:.3f} Hz", "P50/P99 ms", *stats, "over budget", late)


if __name__ == "__main__":
    check()
