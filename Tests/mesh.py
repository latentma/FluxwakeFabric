"""Exercise every 1..4 rank cable graph on loopback, without using a GPU."""
from pathlib import Path
import itertools
import secrets
import socket
import subprocess
import sys
import time


def ephemeral():
    for _ in range(30):
        base = 24000 + secrets.randbelow(24000)
        held = []
        try:
            for i in range(6):
                s = socket.socket()
                held.append(s)
                s.bind(("127.0.0.1", base+i))
            return base
        except OSError:
            pass
        finally:
            for s in held:
                s.close()
    raise RuntimeError("No available ports")


def run(exe, n, edges):
    fields = ";".join(f"{a}-{b}=127.0.0.1,127.0.0.1" for a, b in edges)
    args = [str(exe), "--probe", "--transport", "tcp", "--nodes", str(n),
            "--session", str(secrets.randbits(63)+1), "--port", str(ephemeral())]
    if n > 1:
        args += ["--links", fields]
    group = []
    until = time.monotonic()+45
    try:
        for rank in reversed(range(n)):
            group.append(subprocess.Popen(args+["--rank", str(rank)], text=True,
                                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT))
        for p in group:
            text = p.communicate(timeout=max(1, until-time.monotonic()))[0]
            if p.returncode != 0 or "LAB_PASS" not in text:
                raise RuntimeError(text)
        print("PASS", n, "ranks", " ".join(f"{a}-{b}" for a, b in edges))
    finally:
        for p in group:
            if p.poll() is None:
                p.terminate()
            p.wait()


if __name__ == "__main__":
    exe = Path(sys.argv[1] if len(sys.argv)>1 else ".build/release/fabric-fluid").resolve()
    for n in range(1, 5):
        star = [(0, b) for b in range(1, n)]
        optional = list(itertools.combinations(range(1, n), 2))
        for k in range(len(optional)+1):
            for links in itertools.combinations(optional, k):
                run(exe, n, star+list(links))
