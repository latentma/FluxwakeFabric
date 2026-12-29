# Three-dimensional acoustic updates over Thunderbolt 5

[All 5,400 step durations](../Benchmarks/data/fluid.csv) · [Recompute the results](../Benchmarks/plot_fluid.py) · [Swift package](../README.md)

On an **84,934,656-cell grid**, one Mac completed **101.07 updates/s** and three Macs using direct RDMA completed **177.02 updates/s**. That is **1.75×** the single-Mac throughput. At 10,616,832 cells, one Mac was faster than every distributed configuration. These are headless solver updates through assembly of the pressure preview. **No frames were presented.**

![Headless acoustic update rates and 99th percentile step times for one, two and three Macs](assets/fluid.svg)

## What changed with grid size?

- **10.6 million cells.** Splitting the domain left too little work per node to recover the cost of the exchange. Three Macs over RDMA achieved 0.54× the local rate, even though their P99 was lower.
- **35.8 million cells.** The two-Mac configurations were slower than local execution. Three Macs achieved 1.25× over TCP and 1.38× over RDMA. The three-Mac TCP run had one 19.53 ms step despite a P99 of 5.82 ms.
- **84.9 million cells.** The two-Mac RDMA run exceeded the single Mac's throughput, but had a 30.02 ms step. Three Macs over TCP and RDMA both improved throughput. The longest three-Mac step was 36.43 ms over TCP and 10.43 ms over RDMA.

## What the timers measure

An M5 Max MacBook Pro hosted each run. One or two M5 Max Mac Studio systems joined for the distributed configurations over direct Thunderbolt 5 links. All ran macOS 27.3.1. The workload evolves a coupled FP32 acoustic field. Each node owns part of the grid. Neighboring partitions exchange boundary data and the host merges the preview. Local execution uses the full grid on the host.

Each row represents **one 360-step run**, with the first step retained. Throughput is 360 divided by the elapsed time from the first host start to the last merged preview. This includes gaps between steps. Speedup divides that rate by the local update rate at the same grid size. Setup and the final replay audit are outside that interval.

The per-step timer starts at the actual host start of that step and ends at preview readiness. P50 and P99 are values 180 and 357 after sorting 360 durations in ascending order, counting from one. The last column counts individual durations greater than exactly 1/60 s. This measures a compute budget. It excludes display scheduling, presentation and panel response. The runs establish neither a sustained display rate nor a real-time guarantee.

## All configurations

<!-- fluid:start -->

| Grid | Macs | Path | Updates/s | vs one Mac | P50 ms | P99 ms | Max ms | Over 1/60 s |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 192 × 192 × 288 | 1 | Local | 585.65 | 1.000× | 1.621 | 5.198 | 6.982 | 0 |
| 192 × 192 × 288 | 2 | TCP | 198.63 | 0.339× | 4.971 | 6.501 | 13.005 | 0 |
| 192 × 192 × 288 | 2 | RDMA | 388.58 | 0.664× | 2.319 | 4.754 | 14.211 | 0 |
| 192 × 192 × 288 | 3 | TCP | 266.09 | 0.454× | 3.716 | 5.283 | 6.753 | 0 |
| 192 × 192 × 288 | 3 | RDMA | 318.50 | 0.544× | 3.304 | 4.163 | 5.862 | 0 |
| 288 × 288 × 432 | 1 | Local | 225.00 | 1.000× | 4.398 | 5.481 | 6.717 | 0 |
| 288 × 288 × 432 | 2 | TCP | 198.13 | 0.881× | 4.926 | 7.076 | 22.985 | 1 |
| 288 × 288 × 432 | 2 | RDMA | 213.02 | 0.947× | 4.347 | 7.304 | 17.838 | 1 |
| 288 × 288 × 432 | 3 | TCP | 281.49 | 1.251× | 3.255 | 5.820 | 19.528 | 1 |
| 288 × 288 × 432 | 3 | RDMA | 311.07 | 1.383× | 3.057 | 6.142 | 7.668 | 0 |
| 384 × 384 × 576 | 1 | Local | 101.07 | 1.000× | 9.798 | 10.919 | 11.074 | 0 |
| 384 × 384 × 576 | 2 | TCP | 77.82 | 0.770× | 13.157 | 16.575 | 33.641 | 2 |
| 384 × 384 × 576 | 2 | RDMA | 119.78 | 1.185× | 8.197 | 9.750 | 30.022 | 1 |
| 384 × 384 × 576 | 3 | TCP | 168.90 | 1.671× | 5.761 | 9.542 | 36.428 | 1 |
| 384 × 384 × 576 | 3 | RDMA | 177.02 | 1.752× | 5.559 | 7.464 | 10.434 | 0 |

### Final-state replay

| Grid cells | Bytes compared per run | Pressure drift | Energy drift |
| ---: | ---: | ---: | ---: |
| 10,616,832 | 169,869,312 | 3.67201e-10 | 3.16787e-08 |
| 35,831,808 | 573,308,928 | 7.66973e-10 | 4.38841e-08 |
| 84,934,656 | 1,358,954,496 | 1.81190e-09 | 5.10292e-08 |

<!-- fluid:end -->

Every node reported 360 completed steps. Each host compared the full final field, at 16 bytes per cell, against a single-Mac replay. Across 15 runs the checks covered **10,510,663,680 bytes with zero mismatches**. Within each grid size all five final-state SHA-256 digests matched, with the same recorded pressure and energy drifts. The table reports these dimensionless solver diagnostics once per grid. Both were below 10⁻⁶ in this series. Agreement at the final step checks implementation consistency for this initial condition. It does not establish a bound on discretization error or longer integrations.

## Verify offline

From the repository root run

```sh
python3 Benchmarks/plot_fluid.py --check
```

The [CSV](../Benchmarks/data/fluid.csv) contains relative times only. `step_ns` holds 360 durations in execution order, separated by spaces, and `between_steps_ns` holds the total gap time. The script recomputes elapsed time, rates, percentiles and late-step counts. It checks replay lengths, recorded mismatch counts, digest agreement and drift values, then compares the generated table and chart. The CSV contains no raw field arrays, so the replay itself requires another hardware run.

## Offscreen rendering with a 60 Hz simulation clock

[All 1,800 frame timings](../Benchmarks/data/fluid-trace.csv) · [Recompute](../Benchmarks/check_trace.py)

We advanced one FP32 step, assembled the volume and traced one 1920 × 1080 image before starting another step. We measured wall time from step start through GPU completion. Each configuration used one 600-step window with scripted input. All frames are included, even the first. The overhead of rate limiting between steps is excluded from individual latencies. Each run targeted 60 steps per second. No image was presented to a display. These measurements do not establish screen FPS or input latency.

| Grid | Macs | End-to-end P50 | End-to-end P99 | Over 16.667 ms |
| --- | ---: | ---: | ---: | ---: |
| 384 × 384 × 576 | 1 | 12.140 ms | 13.453 ms | 2 / 600 |
| 384 × 384 × 576 | 3, RDMA | 13.288 ms | 15.939 ms | 3 / 600 |
| 192 × 192 × 288 | 3, RDMA with automatic discovery | 10.558 ms | 13.368 ms | 0 / 600 |

The single Mac had the lower P99 for the matched large-grid pair. The 1.75× advantage in unpaced solver throughput does not carry over to this paced render loop. All three final states matched unsplit Metal replay. Both large runs share the same state digest.

```sh
fluxwake-fabric demo fluid --nodes 3 --transport rdma --size 384 --steps 600 --scripted --hz 60 --headless --trace --verify --output runs/trace
```

Use `--nodes 1` and omit `--transport rdma` for the local reference. Start new workers for each network run. See the [lab guide](fluid.md) for the interactive viewer.

## Ten minutes with three automatically discovered Macs

[Interactive chart in Chinese](https://latentma.github.io/FluxwakeFabric/soak.html) · [36,000 steps, gzipped CSV](data/fluid-soak.csv.gz) · [Summary and hashes](data/fluid-soak.json) · [Tested source](https://github.com/latentma/FluxwakeFabric/tree/e050d079a6479efd3e5a07b60fd655cf51bfd596)

All three installed commands ran from isolated installation prefixes with the original build directories moved away. The controller discovered both workers and the worker-to-worker link without IP arguments. The 192 × 192 × 288 field ran at a target of 60 steps per second with one 1080p offscreen ray trace per step. Each Mac reported a clean, uninterrupted measurement window.

```sh
# Each worker
fluxwake-fabric worker

# Controller
fluxwake-fabric demo fluid --size 192 --steps 36000 --hz 60 --headless --trace --verify --output runs/soak
```

| Clock | P99 | Worst |
| --- | ---: | ---: |
| Actual step start to GPU image completion | 12.799 ms | 14.663 ms |
| Scheduled start to GPU image completion | 14.968 ms | 16.627 ms |
| Interval between consecutive image completions | 20.514 ms | 22.957 ms |

The window took 599.995 seconds. All 36,000 completions preceded their scheduled deadlines, with only **39.6 µs** of slack at the closest call. An early finish followed by a late finish can still give an interval over 16.67 ms. There was no screen presentation in this test. A future deadline is not guaranteed.

The starts in the CSV are relative to the first step. Durations are milliseconds. `field_ready_ms` ends after assembling the preview, `wall_ms` includes offscreen rendering and `trace_gpu_ms` is GPU execution time only. The communication interval can include peer waits. GPU and communication columns need not add to wall time. The controller replayed the field without partitions. Its 169,869,312 bytes matched exactly, including both periodic seams and internal boundaries. The resulting hash also matches the separate unpaced 36,000-step run. Pressure drift was 1.25e−8 and energy drift was 3.90e−8.

Recompute schedule slack from the repository root using integer nanoseconds.

```python
import csv, gzip, hashlib, json
from pathlib import Path

folder = Path("docs/data")
summary = json.loads((folder / "fluid-soak.json").read_text())
raw = gzip.decompress((folder / "fluid-soak.csv.gz").read_bytes())
assert hashlib.sha256(raw).hexdigest() == summary["csv_sha256"]
rows = list(csv.DictReader(raw.decode().splitlines()))
assert len(rows) == 36_000
finish = [round(float(x["start_ms"])*1e6) + round(float(x["wall_ms"])*1e6) for x in rows]
slack = [(i*10**9 - t*60) / 60_000 for i, t in enumerate(finish, 1)]
print("Late steps", sum(s < 0 for s in slack), "Minimum slack in µs", min(slack))
```

## Additional link and recovery tests

- Automatic discovery on the triangle found both waiting workers and all three direct cables. A separate data probe checked six directed paths and eight rounds of halos plus preview assembly. A two-Mac installation run with another cable active used `--nodes 2` and reported the silent interface. Both installed workloads used RDMA without IP arguments.
- On the 192 grid, excluding the worker-to-worker link forced forwarding through the controller. All 360 steps completed at 223.78 updates/s with the same final digest as the direct run. Relay includes a CPU staging copy on the host.
- A separate **36,000-step** unpaced 192-grid run completed in 61.544 s with a field P99 of 1.922 ms. Pressure and energy drift were 1.25e−8 and 3.90e−8. The run had no matching long single-Mac baseline. It shows substantial run-to-run variation and is excluded from the 360-step ratios.
- In a test build, rank 2 exited after step 43. The surviving ranks failed the session. Restarting on one Mac from the complete step-40 checkpoint produced exactly the same step-80 digest as a continuous local run. This was a process failure. Physical cable removal and automatic failover remain untested.
- An independent Double calculation checked 663,552 scalar values after one 48 × 48 × 72 update. Maximum absolute error was 3.04e−7. The fourth rank has loopback communication tests only.
