#!/usr/bin/env python3
"""Run one side of the published two-peer experiment. No remote login required."""
import argparse
import json
import pathlib
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
SIZES = (4096, 1 << 20, 64 << 20)


def matrix():
    for order, wires in (("forward", ("tcp", "rdma", "jaccl")),
                         ("reverse", ("jaccl", "rdma", "tcp"))):
        for size, work in [*( (n, "echo") for n in SIZES ), (SIZES[-1], "affine")]:
            for wire in wires:
                yield order, work, size, wire


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--role", choices=("master", "worker"), required=True)
    ap.add_argument("--bind", required=True, help="local direct-link IPv4")
    ap.add_argument("--host", required=True, help="other Mac's direct-link IPv4")
    ap.add_argument("--port", type=int, default=9000, help="first of 24 consecutive TCP ports")
    ap.add_argument("--out", type=pathlib.Path, required=True, help="new JSON Lines file")
    args = ap.parse_args()
    if not 1024 <= args.port <= 65512:
        ap.error("need 24 usable TCP ports")
    binary = pathlib.Path(subprocess.check_output(
        ["swift", "build", "-c", "release", "--show-bin-path"], cwd=ROOT, text=True).strip()) / "fabric-bench"
    adapter = ROOT / ".build/jaccl/libFabricJACCL.dylib"
    if not binary.is_file() or not adapter.is_file():
        ap.error("run swift build -c release and bash Benchmarks/JACCL/build.sh first")
    with args.out.open("x", encoding="utf8") as out:
        for index, (order, work, size, wire) in enumerate(matrix()):
            command = [str(binary), "--role", args.role, "--bind", args.bind, "--host", args.host,
                       "--port", str(args.port + index), "--transport", wire, "--workload", work,
                       "--bytes", str(size), "--rounds", "50", "--warmup", "5", "--timeout-ms", "30000"]
            if wire == "jaccl":
                command += ["--jaccl-lib", str(adapter)]
            if args.role == "worker":
                time.sleep(.25)
            print(f"{index+1:02}/24 {order} {work} {size} {wire}", file=sys.stderr, flush=True)
            result = subprocess.run(command, check=True, text=True, stdout=subprocess.PIPE, timeout=180)
            line, = [s for s in result.stdout.splitlines() if s.startswith("CMB_RESULT ")]
            item = json.loads(line[11:])
            item["order"] = order
            print(json.dumps(item, separators=(",", ":")), file=out, flush=True)


if __name__ == "__main__":
    main()
