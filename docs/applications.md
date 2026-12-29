# When does distributing a Metal workload help?

Three M5 Max Macs sped up a large fluid simulation, slowed down a small one and updated indirect lighting without making the renderer wait for each result. The deciding factors were **how much computation each transfer unlocked** and **whether the next frame needed the answer**.

We built **ClusterMemoryBus** and **MetalCore** while developing the Fluxwake game engine, then extracted the reusable parts into **Fluxwake Fabric**. The measurements below come from the earlier engine prototypes. The public package excludes the game, scene assets, CFD solver and probe renderer. The data below let readers check selected calculations. The application runs cannot be reproduced from this package alone. Use the [benchmark runner](../Benchmarks/run.py) to evaluate the current code. The historical results carry no performance guarantee.

| Workload | What crosses the link | What happens when a result is late |
| --- | --- | --- |
| Partitioned fluid simulation | Two layers of neighboring cells at each stage | Interior cells can advance independently. Boundary cells need both current neighbors. Reject an incomplete step. |
| Asynchronous lighting | A small scene snapshot out, a grid of light probes back | Keep drawing with the latest valid grid. Discard obsolete or expired updates. |
| Work that must finish in the current frame | Inputs and a mandatory result on the critical path | Start locally. Measure the entire deadline before introducing another machine. |

## Three-Mac CFD with direct halo exchange

A MacBook Pro and two Mac Studio computers formed a triangle of Thunderbolt 5 RDMA links. All three computed equal slabs along the Z axis. The two workers exchanged their shared boundary directly. Each Mac kept its subdomain resident between steps. A halo is a copy of the neighboring cells needed to update a partition edge.

The test used periodic, source-free compressible Euler flow with nonzero flux across the seams. The full grid and partitions ran the same FP32 Metal kernel, second-order reconstruction, HLLC flux and two-stage SSP-RK2 integrator. The time step was 1/262,144 s and cell spacing was 1/64 m. Each stage exchanged two cell layers per face. The overlapped schedule computed the interior while the two links were active, then advanced the boundary after both receives completed.

![Spatial decomposition with interior work while matching halo data arrives. Illustrative schedule.](assets/pipeline.svg)

[How the dependency works](parallelism.md) · [Measured MLS-MPM snapshot pipeline](mpm.md)

### How large was the benefit?

![All eight CFD grid shapes compared with one Mac, with and without initial distribution and final collection](assets/cfd-scaling.svg)

The [36 paired measurements](data/cfd-paired.csv) cover eight grid shapes. Four shapes exceeded 2× solver speedup. The table includes all eight shapes. Times are median milliseconds per step. Speedups are medians of **paired ratios**. Dividing the displayed medians can give a different answer, especially for the smallest case.

| Grid | Steps per trial | Pairs | One Mac | Three Macs, serial | Three Macs, overlapped | With distribution and collection | Solve speedup | With transfers |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 64 × 64 × 96 | 32 | 5 | 1.088 | 4.000 | 1.931 | 1.996 | 0.51× | 0.49× |
| 64 × 64 × 192 | 512 | 1 | 1.501 | 2.565 | 1.310 | 1.318 | 1.15× | 1.14× |
| 192 × 192 × 192 | 24 | 5 | 11.521 | 8.145 | 5.877 | 6.777 | 1.96× | 1.70× |
| 256 × 256 × 96 | 24 | 5 | 10.355 | 8.753 | 5.443 | 6.361 | 1.90× | 1.63× |
| 128 × 128 × 576 | 24 | 5 | 15.124 | 9.064 | 7.340 | 8.545 | **2.06×** | 1.77× |
| 256 × 256 × 144 | 24 | 5 | 15.192 | 10.737 | 7.480 | 8.739 | **2.03×** | 1.74× |
| 384 × 256 × 96 | 24 | 5 | 15.193 | 11.729 | 7.525 | 8.811 | **2.02×** | 1.72× |
| 128 × 128 × 1,152 | 24 | 5 | 29.846 | 15.040 | 13.394 | 15.676 | **2.23×** | 1.91× |

The host ran each single-Mac reference on the same frozen initial field. After two warmup steps, trials alternated the order of the two distributed schedules. Both distributed timings include halo traffic and synchronization. The serial schedule waited for the interior to finish before starting communication. The last timing column adds initial distribution and final collection, amortized over the trial. Compilation, connection setup and offline CPU checks were outside the timers. The 512-step case was a single drift check.

**Overlap alone could not rescue the small grid.** Starting communication earlier cut its distributed step time substantially, yet one Mac finished sooner. For the 192³ grid, about 99% of the measured payload-send time overlapped interior GPU work. Counting the entire neighbor exchange, including waits, reduced that figure to 84%. These percentages compare local software intervals with local GPU timestamps. They do not measure cable utilization.

### Did the partitions agree?

Across 2,784 distributed steps in this series, the audit compared 611,057,664 final cell records with the full-grid runs. All eight FP32 words per cell matched bit for bit. The three seams, including the periodic wrap, had zero **additional** density jump relative to the reference. Real spatial gradients remained. Face fluxes matched bit for bit at the final stage of the last step of each measured run.

The [conservation data](data/cfd-conservation.csv) contain seven integrals per grid shape. Each drift is the absolute change in the integral divided by the initial integral of the cellwise absolute values. This avoids division by nearly cancelling signed momentum. Accumulation used compensated FP64 sums.

| Maximum relative drift | Mass | Momentum, largest component | Total energy | Larger of two tracers |
| --- | ---: | ---: | ---: | ---: |
| Eight grid shapes | 7.41 × 10⁻⁷ | 5.43 × 10⁻⁸ | 5.20 × 10⁻⁸ | 2.40 × 10⁻⁷ |

Mass drift peaked in the 512-step run, close to the 10⁻⁶ test threshold. Agreement with the single-Mac solver establishes partition consistency for these runs. Longer time horizons, convergence against a physical reference, viscosity, solid boundaries and external forcing require separate tests. A deliberately stale boundary message stopped the distributed step. Cable removal and automatic continuation were outside this test.

## What if the host also renders?

**The fastest CFD split also gave the host less time to draw.** Compare each three-Mac solve to its own one-Mac run with the same rendering load. A busy baseline can yield a larger speedup while taking longer per step. Each 192³ solver ran alongside the application, independently of the displayed scene. These historical tests used the same FP32 grid and numerical update for a given pair.

![Selected three-Mac partitions, with CFD acceleration and host presentation outcomes shown separately](assets/cfd-render.svg)

[Download the 19 aggregate rows](data/cfd-render.csv) or verify all ratios with `python3 Benchmarks/plot_render.py --check`. Each ratio divides cumulative baseline time by cumulative distributed time for that row. Both distributed times include neighbor communication. The inclusive figure adds the measured setup and agreement interval plus distribution and collection. It excludes launching the app, building the connection and offline verification.

### Variable-rate rasterization

The host used a 120 Hz display, a 3456 × 2234 logical image, a 2584 × 1640 physical raster grid and a 1440 × 900 full-rate core. No frame generation or upscaling. The camera was stationary. Two sessions shared some partitions. Each fixed split below contains 1,440 steps. We pooled actual presentation gaps with **both endpoints** inside distributed solve windows. Short windows and unshown submissions limit interpretation.

| Host / workers | Single ms/step | Three Macs ms/step | Solve | With I/O | FPS | P99 ms | Unshown submissions |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 48 / 72 / 72 | 14.562 | 6.118 | **2.380×** | **2.309×** | 96.91 | 50.00 | 36 |
| 64 / 64 / 64 | 14.039 | 6.563 | 2.139× | 2.090× | 110.94 | 16.67 | 0 |
| 32 / 80 / 80 | 14.121 | 6.705 | 2.106× | 2.043× | 107.45 | 50.00 | 23 |
| 16 / 88 / 88 | 14.222 | 7.249 | 1.962× | 1.904× | **119.37** | **8.33** | 0 |

Moving layers off the host improved frame pacing in the 16 / 88 / 88 case. The throughput leader was 48 / 72 / 72. Neither result establishes sustained 120 FPS in an interactive workload.

### Mixed gameplay replay

A separate 120-second raster replay interleaved one-Mac references, three-Mac solves, checks and scene rendering. The 16 / 88 / 88 split covered 2,880 solver steps. It reached **2.428×** for the solve and **2.357×** with I/O. The display delivered **77.27 FPS** and a **58.33 ms** P99 over 1,595 presentation intervals within those distributed solve windows. Restricting them to active firing left 10.94 seconds and 758 intervals at 70.35 FPS. The full mixed run, including the serial references, averaged 46.78 FPS. There was no uninterrupted 120-second run of that one split.

### Native path tracing

A separate fixed-camera test ran a 192³ simulation alongside a native 3456 × 2234 path-traced scene. The renderer and simulation shared the host GPU. The simulation did not drive the scene. Rendering alone delivered **33.19 FPS** with a **37.50 ms** P99 frame interval on a 120 Hz display.

Each fixed split below accumulated 1,440 distributed steps across two sessions. The three numbers give the Z layers on the host and each worker. Solve speedup divides accumulated single-Mac solve time by accumulated distributed solve time, both with rendering active. Frame intervals come from actual presentations during distributed solves, including the interval crossing each window's start.

| Host / workers | Distributed ms/step | Solve speedup | Presented FPS | P99 interval | Intervals |
| --- | ---: | ---: | ---: | ---: | ---: |
| 48 / 72 / 72 | 7.377 | 2.455× | 18.11 | 66.67 ms | 193 |
| 16 / 88 / 88 | 7.552 | 2.397× | 27.81 | 41.67 ms | 304 |
| 8 / 92 / 92 | 7.708 | 2.347× | 30.27 | 41.67 ms | 336 |

At 48 / 72 / 72 the rendering host alone needed 18.111 ms per step. The three Macs needed 7.377 ms, or 7.584 ms including I/O. That is **2.455×** for the solve and **2.388×** with I/O. The fastest solve left little time for drawing. Giving the host eight layers retained 95.7% of the fastest measured solve throughput and improved frame pacing. **No tested split reached 120 FPS.** The short samples also make P99 sensitive to entry frames. Across the broader rendering study, all 176 checkpoints matched the reference state and checked fluxes. The largest relative drift was 8.66 × 10⁻⁷.

In a separate migration test, each policy ran three continuous 384-step trajectories with checks every 64 steps. A feedback policy that converged to 8 / 92 / 92 cost 8.458 ms/step including transfers and migration. A fixed 16 / 88 / 88 split took 8.195 ms/step under that same schedule. A stable partition can save more than repeated rebalancing.

## Asynchronous dynamic diffuse global illumination

The lighting experiment used a different renderer and workload. Two workers maintained near and far probe grids over independent links. The host sent a 2,112-byte snapshot to each worker. It copied completed results into immutable local Metal snapshots so the receive slots could be reused while frames were in flight.

| Layer | Grid | Bytes per reply | Distinct visible updates per lit second | Median request to reply, including GPU |
| --- | --- | ---: | ---: | ---: |
| Near | 16 × 16 × 16 | 786,432 | 44.99 | 2.05 ms |
| Far | 24 × 12 × 40 | 2,211,840 | 26.12 | 2.87 ms |

The host used Metal variable rasterization rate, a 2584 × 1640 physical raster and 3456 × 2234 output on a 120 Hz display. Upscaling and frame generation were off. The same executable ran four 120-second windows in off / on / on / off order, with the camera fixed and lights changing every second. Physics remained at approximately 60 Hz. The distributed CFD test above was inactive.

| Probe updates | Presented intervals | FPS | P99 interval | Intervals over 20.83 ms | Submissions without a presentation timestamp |
| --- | ---: | ---: | ---: | ---: | ---: |
| Off | 28,092 | 117.06 | 16.67 ms | 75 | 35 |
| On | 28,101 | 117.10 | 16.67 ms | 131 | 67 |

The [probe measurements](data/probes.json) pool intervals within each condition. FPS is the interval count divided by their summed duration. P99 uses the nearest rank. The two on-minus-off FPS differences were +3.03 and −2.95. More long intervals appeared with probes enabled. Two runs per condition leave both the cause of that tail and the steady frame cost uncertain.

**When did the lighting actually change on screen?** Across 180 light changes, the first presented frame containing both fresh grids arrived after **32.77 ms P50**, **41.18 ms P95** and **57.74 ms P99**. Timing began when the engine received the event and ended at the presentation timestamp. It excludes external command polling and panel response. These delays include snapshot scheduling, adoption and presentation, which explains why they exceed either link's request time.

The workers evaluated one diffuse bounce with 128 rays per probe against cached opaque geometry. Moving occluders, new openings and transparency were outside the model. In a separate matched image pair with two controlled lights, 41.13% of pixels changed in at least one 8-bit RGB channel. In the moving fixture sequence, at most 20 pixels changed by more than two code values in any channel. Both sequences ended with zero differences after the lights went out. Pixel differences alone cannot establish lighting accuracy. This test leaves open how a moving camera performs, whether one worker suffices and how TCP would compare at the same quality.

![Light probes off and on, long presentation gaps, and latency for both light volumes to appear together](assets/probe-latency.svg)

## Does a second independent link double throughput?

In a separate three-Mac task benchmark, a host sent 64 MiB and collected 64 MiB per independent tile. Each single-link run used 96 jobs. A dual-link run processed 192 jobs, 96 per worker. All jobs were checked. The timer covered input preparation, scheduling, communication, GPU work, host verification and committing the last result. Initial connection and registration were outside the timer.

| Trial | Worker A alone, GB/s | Worker B alone, GB/s | Both, GB/s | Both / faster single |
| --- | ---: | ---: | ---: | ---: |
| 1 | 6.82868 | 6.85942 | 13.66161 | 1.992× |
| 2 | 6.83791 | 6.85733 | 13.66839 | 1.993× |
| 3 | 6.84401 | 6.82047 | 13.72633 | 2.006× |

The median was **13.668 GB/s and 1.993×**. The work count doubled. The third ratio is consistent with small run-to-run differences. This test measures aggregate verified throughput across two links. The [CFD timings](#three-mac-cfd-with-direct-halo-exchange) measure the time to solve one fixed problem.

## Choosing a first workload

Measure a single-Mac reference first. For a stencil, vary the boundary area and the number of resident steps before returning the field. For lighting, record how old a result is when a frame actually presents it. For either workload, include failed or late updates and compare the same precision, rendering settings and output checks across configurations.
