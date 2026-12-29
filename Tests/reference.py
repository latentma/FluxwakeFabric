#!/usr/bin/env python3
"""Check a default --size 48 --steps 1 --checkpoint-every 1 snapshot.

Usage: python3 Tests/reference.py path/to/snapshot.ffw

This is an independent binary64 check of the first staggered step from rest.
It reads every cell, including the periodic seams and both sides of the wall.
"""

import argparse
import hashlib
import math
from pathlib import Path
import struct

N, DEPTH = 48, 72
COUNT = N * N * DEPTH
CFL, SIGMA = 0.36, 0.083
CENTER, RADIUS = (0.5, 0.5, 0.5), 0.123
LIMIT = 2e-5
HEADER = struct.Struct("<4sIQ3fI")
CELL = struct.Struct("<4f")
COMPONENTS = ("p", "vx", "vy", "vz")


def read_snapshot(path):
    size = HEADER.size + COUNT * CELL.size + 32
    with path.open("rb") as f:
        blob = f.read(size + 1)
    if len(blob) != size:
        raise ValueError(f"expected exactly {size} bytes")
    data = memoryview(blob)
    if hashlib.sha256(data[:-32]).digest() != blob[-32:]:
        raise ValueError("checkpoint SHA-256 mismatch")
    magic, n, step, x, y, z, reserved = HEADER.unpack_from(data)
    if (magic, n, step, reserved) != (b"FFW1", N, 1, 0):
        raise ValueError("expected FFW1, size 48, step 1 and a zero reserved word")
    if struct.pack("<3f", x, y, z) != struct.pack("<3f", *CENTER):
        raise ValueError("reference requires the default obstacle center")
    return data[HEADER.size:-32]


def points():
    for z in range(DEPTH):
        for y in range(N):
            for x in range(N):
                yield x, y, z


def index(x, y, z):
    # Periodic neighbors. Solver Z spans 1.5 times the width in X.
    return (z % DEPTH * N + y % N) * N + x % N


def first_step():
    pressure = [0.0] * COUNT
    blocked = bytearray(COUNT)
    for i, (ix, iy, iz) in enumerate(points()):
        x, y, z = (ix + 0.5) / N, (iy + 0.5) / N, (iz + 0.5) / DEPTH
        r2 = ((x - CENTER[0]) ** 2 + (y - CENTER[1]) ** 2
              + (1.5 * (z - CENTER[2])) ** 2)
        if r2 < RADIUS ** 2:
            blocked[i] = 1
            continue
        xy2 = (x - 0.5) ** 2 + (y - 0.5) ** 2
        scale = -0.5 / SIGMA ** 2
        pos = math.exp(scale * (xy2 + (1.5 * (z - 0.275)) ** 2))
        neg = math.exp(scale * (xy2 + (1.5 * (z - 0.725)) ** 2))
        pressure[i] = pos - 0.7 * neg

    # With zero initial velocity the first pressure update is a masked
    # six-neighbor Laplacian. Closed faces contribute exactly zero flux.
    # The stored velocities live on the three positive faces of this cell.
    for i, (x, y, z) in enumerate(points()):
        if blocked[i]:
            yield (0.0, 0.0, 0.0, 0.0)
            continue
        neighbors = (index(x + 1, y, z), index(x, y + 1, z), index(x, y, z + 1),
                     index(x - 1, y, z), index(x, y - 1, z), index(x, y, z - 1))
        p = pressure[i]
        delta = [0.0 if blocked[j] else pressure[j] - p for j in neighbors]
        yield (p + CFL ** 2 * math.fsum(delta),
               -CFL * delta[0], -CFL * delta[1], -CFL * delta[2])


def check(path):
    data = read_snapshot(path)
    maxima = [0.0] * 4
    worst = (0.0, None)
    visited = 0
    for xyz, actual, expected in zip(points(), CELL.iter_unpack(data), first_step()):
        for lane, (a, b) in enumerate(zip(actual, expected)):
            if not math.isfinite(a):
                raise ValueError(f"nonfinite {COMPONENTS[lane]} at {xyz}")
            diff = abs(a - b)
            maxima[lane] = max(maxima[lane], diff)
            if diff > worst[0]:
                worst = diff, (xyz, COMPONENTS[lane], a, b)
        visited += 1
    if visited != COUNT:
        raise ValueError(f"only compared {visited} cells")
    if worst[0] >= LIMIT:
        xyz, name, a, b = worst[1]
        raise ValueError(f"max error {worst[0]:.9g} at {xyz} in {name}, "
                         f"got {a:.10g}, expected {b:.10g}, limit < {LIMIT}")
    stats = " ".join(f"{k}={v:.8g}" for k, v in zip(COMPONENTS, maxima))
    print(f"PASS cells={visited} values={visited * 4} max_abs_error={worst[0]:.8g} {stats}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("snapshot", type=Path)
    try:
        check(parser.parse_args().snapshot)
    except (OSError, ValueError) as exc:
        parser.exit(1, f"FAIL {exc}\n")
