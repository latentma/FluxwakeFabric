# MLS-MPM on two Macs: independent jobs and a snapshot pipeline

**Two independent simulations finished 1.91–1.97× as fast on two Macs.** A different experiment kept one simulation on one worker and returned 24 particle snapshots. Pipelining those transfers reduced the full job time by **4.4–5.6%** relative to waiting after each identical snapshot copy. These experiments answer different questions.

[Job times](data/mpm-runs.csv) · [Solver checks](data/mpm-solves.csv) · [Per-snapshot intervals](data/mpm-transfers.csv) · [Recompute](../Benchmarks/plot_mpm.py) · [Parallelism guide](parallelism.md)

The experiments used the published [0.1.0 transport](https://github.com/latentma/FluxwakeFabric/tree/0.1.0) with an external moving least squares material point method (MLS-MPM) solver and a private integration harness. The CSVs support an independent check of the statistics. The package does not ship that solver or its assets. This is **not a decomposition of one MPM problem across GPUs**. The [earlier CFD study](applications.md) did partition a single problem.

## 1. How fast can two independent jobs finish?

![Two complete jobs run sequentially on one Mac or concurrently on two](assets/mpm-tasks.svg)

| Actual particles per job | One Mac twice | Two Macs once each | Batch throughput ratio |
| ---: | ---: | ---: | ---: |
| 492,990 | 1,264.88 ms | 660.89 ms | 1.91× |
| 1,096,260 | 2,492.12 ms | 1,285.19 ms | 1.94× |
| 2,191,210 | 4,876.04 ms | 2,470.49 ms | 1.97× |

The sequential case ran two fresh solves on the host. The concurrent case ran one on each Mac. Both executed two independent instances of the same preset, with no state exchange between solves. Both used a small command and acknowledgement on an established channel. The host measured elapsed time until both jobs finished. No particle arrays crossed the link. A general-purpose task queue could also exploit this independence. The gain measures parallel job execution, **not an RDMA speedup**.

## 2. What does one worker pay to export results?

The worker ran all 336 substeps in every row. Only the output policy changed. A full snapshot contains the current positions and masses of all seeded particles in FP32 (`x, y, z, mass`). It excludes velocity, deformation, grid and rigid-body state. It cannot restart the solver. The two solver allocations were registered once. Direct transmission selected the current allocation after the GPU finished each output frame.

Host-observed elapsed time in **milliseconds**. Lower is better. Each cell is a median of six complete runs.

| Worker output policy | 492,990 | 1,096,260 | 2,191,210 |
| --- | ---: | ---: | ---: |
| Resident, completion only | 631.88 | 1,243.08 | 2,431.51 |
| Direct, final snapshot | 632.37 | 1,247.90 | 2,437.92 |
| Direct, every sixth frame (4 snapshots) | 637.03 | 1,254.33 | 2,457.45 |
| Direct, every frame (24 snapshots) | 661.62 | 1,306.96 | 2,581.04 |
| Direct, 64 KiB prefix every frame | 637.21 | 1,250.52 | 2,438.91 |
| GPU copy and synchronous send, every frame | 666.62 | 1,314.59 | 2,587.93 |
| GPU copy and pipelined send, every frame | 637.33 | 1,252.07 | 2,444.04 |

The prefix test returns the first 4,096 records in the current ordering. This changes output coverage. It does not change the numerical work. Particle sorting can change which records occupy that range. Use it to estimate the cost of a compact view, never as a substitute for a complete field. Sending less often also changes freshness. Small differences between six-run medians can be noise.

## 3. What did the pipeline actually hide?

![Measured worker GPU execution and send-call intervals at the first output boundary](assets/mpm-pipeline.svg)

Both matched modes GPU-blit every output to one of two additional registered snapshot buffers and wait for that copy to finish. The synchronous mode then sends and checks the result before advancing. In pipeline mode a single serial network queue owns the send. The solver can proceed while that queue drains. A leased buffer cannot be written again until its previous send and checksum finish. The last send drains before the host timer stops. No output frames were dropped.

| Actual particles | Bytes per full snapshot | Direct send P50 | Pipeline send time overlapping solver GPU | Elapsed time saved vs synchronous copy |
| ---: | ---: | ---: | ---: | ---: |
| 492,990 | 7,887,840 | 1.159 ms | 82.8% | 4.4% |
| 1,096,260 | 17,540,160 | 2.348 ms | 89.2% | 4.8% |
| 2,191,210 | 35,059,360 | 4.439 ms | 92.4% | 5.6% |

Direct send P50 uses the 144 worker-side `slice` calls in the direct every-frame case at each size. The overlap column uses all 144 pipelined sends per size. Intersect each worker-side call interval with the solver command buffers' [GPU execution intervals](https://developer.apple.com/documentation/metal/mtlcommandbuffer/gpustarttime) on that same Mac. Divide summed intersection duration by summed send-call duration. Calls include control and completion waits. These intervals measure application overlap, not physical wire occupancy. The figure shows the first measured block and the first output boundary in each mode. The times in the CSV are relative to that run's first GPU start.

Elapsed savings use `1 − median(pipeline) / median(syncCopy)`. This denominator includes the whole solve, so hiding most send time can still save only a small fraction of a job.

## What we held fixed and checked

- Two M5 Max Mac Studio systems, 36 GiB each, one direct Thunderbolt 5 link, macOS 27.3.1, SDK 27.3, Swift 6.4.4, Release builds on 2026-12-29. One exclusive run per pair and particle budget with interference monitoring on both peers. Matching solver sources and library revision on both peers.
- Fixed solid specimen preset, 160 × 144 × 112 background grid, 24 output frames, 14 adaptive substeps per frame. Requested particle budgets of 500,000, 1,100,000 and 2,200,000. Solver capacity rounded up to a page boundary. Counts in the tables are actually seeded particles. The original mixed-precision configuration packs deformation and affine state in half precision. Positions and masses remain FP32. The mathematical kernels and output step counts stayed unchanged.
- The 2.8 ms preset target sets a step budget. Device-reported simulated time ranged from **0.873 to 1.187 ms** because the solver adapts its time step. These are equal-step comparisons. They do not establish equal progress to a fixed simulated time, physical convergence or material accuracy.
- One excluded paired warmup at each size. Six blocks of nine cases, rotated and reversed in pairs. The host clock spans dispatch through acknowledgement and local completion, including reset, initial mass scan, solve, snapshot processing, final audit and any outstanding send. Initial setup and post-run log comparison are outside. Each table uses medians. The batch ratio divides the two medians. There are too few whole-job repetitions for useful P99 estimates.
- **162 timed cases, 198 complete solves, 1,818 received snapshots, 27,973,471,872 payload bytes.** Both peers computed CRC32 over the full length of each participating snapshot and all same-transfer pairs matched. A 16-byte receive guard stayed intact. CRC32 detects accidental changes and is not authentication. GPU completion and finite position, mass, velocity and damage checks passed. The initial and final sum of stored particle masses matched in every measured solve. This check alone cannot establish momentum or energy conservation, or bitwise agreement between independent simulations.

Run `python3 Benchmarks/plot_mpm.py --check` in the current checkout. It checks case order, counts, transfer lengths, CRC pairs, timing consistency and the two charts. The source CSVs contain numerical observations only.
