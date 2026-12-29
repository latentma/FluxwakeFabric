# When do three Macs help?

[Watch Pulse and rotate the pressure field](https://latentma.github.io/FluxwakeFabric/pulse.html) · [Video](assets/fluxwake-pulse.mp4) · [Run the Swift sweep](../Examples/ParameterSweep/README.md) · [Check the data](../Benchmarks/plot_limits.py)

Three Apple M5 Max Macs running macOS 27.3.1 participated. The host was a MacBook Pro. Each Mac Studio had a direct Thunderbolt 5 connection to the host. The coupled experiments also used a direct worker-to-worker link. The machines exchanged explicit two-sided RDMA messages. The native application experiments used the engine-side transport that preceded the standalone package. The sweep uses the public libraries. GPU isolation was required for timed samples on the participating machines. A single accepted run describes these machines and this workload.

## Pulse brings one simulation to 60 updates per second

[![Replayed pressure field and counters from two native Metal runs](assets/pulse.png)](https://latentma.github.io/FluxwakeFabric/pulse.html)

The 192 × 192 × 288 periodic Euler grid holds 10,616,832 cells. In the distributed run, each GPU owns 96 planes. At each of two SSP-RK2 stages, all three compute their interior while exchanging two FP32 ghost planes per face with both neighbors. They use the received states to update the boundary. Each full step sends 12 faces of 2,359,296 bytes, totaling **27 MiB** across three links. The host also receives two 110,592-byte pressure samples per step. Each step has a new state, a fresh exchange and a distinct rendering input.

The MacBook Pro traces primary volume rays, light transmittance and a reflected ray from a planar floor in a Metal fragment shader. All three Macs calculate the fluid. One renders the image. This is software ray traversal in Metal at 1280 × 720. It uses a visual transfer function, with no claim of hardware triangle traversal, calibrated optical properties or a general game path tracer.

The two displayed runs use the same camera path, image shader, grid, precision, time step and 600-step horizon. The host first runs the unsplit solver, then a three-Mac capture-only control, then the three-Mac displayed solve. Each phase warms up on a separate 24-step reference before resetting. Results below cover the full timed sequences in order, including their first frames. There is one such sequence per configuration. No interleaved repetitions establish a confidence interval.

| Native timed presentation | One Mac + rays | Three Macs, field only | Three Macs + rays |
|---|---:|---:|---:|
| Solver on host, median | 22.08 ms | 8.82 ms | 8.77 ms |
| Full field ready on host, median | 22.35 ms | 10.23 ms | 10.16 ms |
| Full field ready, P99 | 26.55 ms | 13.39 ms | 13.36 ms |
| Fields ready within 16.667 ms of actual start | 0/600 | 599/600 | 599/600 |
| Image command buffer, median | 2.06 ms | — | 1.26 ms |
| Presented frames | 600 | — | 600 |
| Observed FPS | 44.32 | — | 60.00 |
| Presentation interval, P99 | 33.33 ms | — | 16.67 ms |
| Intervals above 20.83 ms | 409/599 | — | 0/599 |
| Solver start to presentation, median | 44.77 ms | — | 43.65 ms |
| Solver start to presentation, P99 | 52.17 ms | — | 45.12 ms |

The host paces starts against an absolute 60 Hz clock. Each drawable requests presentation at its scheduled start plus two 60 Hz periods. The single GPU falls behind that schedule. The distributed field missed its 16.67 ms budget once, taking 18.71 ms. Presentation buffering absorbed the overrun. Actual drawable presentation timestamps give 599 intervals across 600 frames. Dividing 599 by elapsed display time yields FPS. Nearest rank gives P99. The counters align both runs at their first visible frame. At the final three-Mac presentation, one Mac had displayed **446 frames**. The rendered update rate improved by **35.4%**. The ratio of median field-ready times is about 2.20×.

**Wall time and simulation time differ.** The spatial increment is 1/64 m. The physical time step is 1/262,144 s. Ten seconds of viewing cover 2.289 ms of simulated time. This is a demonstration of coupled update cadence. It does not establish a hard real-time deadline, ten physical seconds of CFD, input-to-photon latency or thermal stability over a long session.

### What is in the recording?

The FP32 solver stays separate from display sampling. Each GPU extracts pressure at one cell per 4 × 4 × 4 block after RK2, with FP16 used only for this diagnostic. The 48 × 48 × 72 gathered samples are checked against the unsplit reference at **every step**. All 84,934,656 final FP32 words match. The three final interfaces have zero flux bit differences and zero density-jump error relative to the reference. Final relative mass and energy changes are 2.59 × 10⁻⁷ and 2.89 × 10⁻⁷. The largest tracked conservation residual is 3.12 × 10⁻⁷. These checks compare implementations of the same discretization. They do not bound the discretization error.

The video renders all 600 recorded fields again with the Metal shader and adds the measurement overlay outside timing. The 1080p layout contains the 1280 × 720 image. Amber floor lines show the two internal cuts. The third interface joins the periodic ends. The shader subtracts each sampled XY plane’s mean so that bulk compression does not obscure the waves. The web viewer interpolates 101 quantized field snapshots for orbit controls. Its FPS labels come from the native application. Browser performance varies with the device.

The earlier immediate-presentation run reached 60.05 FPS with 16 of 599 intervals longer than 20.83 ms, P99 of 25.00 ms and median start-to-display of 31.96 ms. The later run traded about 11.69 ms of latency for more even delivery. The visual mapping and sample count also changed between runs, so this comparison does not isolate scheduling alone. Both captures contained identical pressure samples. A development attempt that compared a 24-step warm-up with a 600-step endpoint was rejected, and separate references were used for the completed runs.

[Timed CSV](data/live-timed.csv) · [Timed audit](data/live-timed.json) · [Immediate CSV](data/live-match.csv) · [Immediate audit](data/live-match.json) · [Field metadata](data/pulse.json) · [WebGL source](pulse.js)

Each CSV contains run 2 (single), 3 (capture) and 4 (three with rays). Timestamps are relative to each phase’s first target in nanoseconds on the host. `solved` is host-local boundary completion. `ready` includes sampling and assembly of all three fields. `posted` records return from the presentation submission. GPU start and end cover upload, visualization and tracing. `shown` is the drawable presentation timestamp. Blank columns are inapplicable. The binary stores zlib-compressed second time differences modulo 256. Integrate twice in unsigned bytes along time. Use the metadata step list, X fastest, and reconstruct display pressure in Pa as `160 × sinh((code − 128) / 36)`. The numerical and optical diagnostics never feed the solver.

## Larger resident domains

![CFD and fixed-payload sweep speedups](assets/scale.svg)

Three paired trials per main case, each advancing 24 steps from the same state. Each pair also runs a serialized three-Mac control. The distributed solve includes all halo traffic and completion barriers. Inclusive time starts before the initial scatter and ends after the final collection and flux readback. The first and last transfers use bounded registration windows. Compilation, connection setup, input preparation and later CPU validation are outside the timers.

| Cells | One GPU ms/step | Three GPUs ms/step | Including transfers ms/step | Solve ratio | Inclusive ratio |
|---|---:|---:|---:|---:|---:|
| 384 × 384 × 384 | 108.20 | 38.18 | 46.41 | 2.83× | 2.32× |
| 512 × 512 × 510 | 267.99 | 88.70 | 112.57 | 2.90× | 2.29× |
| 256 × 256 × 2,040 | 292.19 | 89.02 | 112.25 | 3.26× | 2.58× |
| 512 × 512 × 768 | 426.86 | 136.03 | 171.77 | 3.13× | 2.48× |

Each time is a median. Speedups are medians of per-pair ratios, so dividing the time columns can give different answers. Two domains have 133,693,440 cells. The deeper shape’s single-GPU time is slower and the three-GPU times are nearly identical. The ratio above three is specific to this baseline and geometry. It cannot establish general superlinear scaling.

The largest state contains 201,326,592 cells or 6 GiB at 32 bytes per cell. Its full rerun had zero state and interface mismatches and a worst tracked relative drift of 1.22 × 10⁻⁸. The [16-pair CSV](data/cfd-scale.csv) also includes one six-step pilot and three earlier pairs for the largest shape after a reservation retry (3.05× / 2.41×). The table uses the fresh complete rerun. The fraction columns are overlap over transmitted intervals in a whole dataset and repeat across its rows. They cannot be summed. The [earlier eight-shape series](applications.md) includes small cases where distribution lost time.

## A fixed 16 MiB parameter sweep

[Build the independent Swift example](../Examples/ParameterSweep/README.md) · [All 60 rounds](data/sweep.csv)

786,432 nonlinear oscillator trajectories use a fixed FP32 RK4 step. A third stays local. Two workers each receive 4 MiB of inputs and return 4 MiB of outputs. The same 16 MiB crosses the links per round at every horizon. Results compare the same number of GPU updates per case. Each horizon uses two warm-ups and ten measured pairs alternating order.

| Steps per case | One GPU median | Three GPUs median incl. transfers | Paired speedup |
|---:|---:|---:|---:|
| 16 | 0.478 ms | 2.262 ms | 0.24× |
| 128 | 3.522 ms | 3.423 ms | 1.02× |
| 1,024 | 4.960 ms | 9.833 ms | 0.50× |
| 4,096 | 20.170 ms | 9.200 ms | 2.12× |
| 8,192 | 40.051 ms | 20.170 ms | 2.15× |

This is one ordered sweep. The nonmonotonic 1,024-step result rules out a simple universal cutoff. Test your actual horizon and data movement. Every result buffer matched the single GPU bit for bit. The largest spot-check discrepancy across the measured rounds was below 3.1 × 10⁻⁶ against the CPU Double implementation. These timings do not establish a speedup for a particular financial model or a full physics engine.

## A game at a 60 FPS target

![Native presentation intervals for local and remote lighting updates](assets/native-raster.svg)

[Thirteen runs](data/native-raster.csv) · [Presentation intervals](data/native-intervals.json) · [Chart and checks](../Benchmarks/plot_native.py)

The host rendered native 3456 × 2234 raster frames with 4× MSAA, 16× anisotropy, fixed physics, no upscaling or frame generation and the application’s variable-rate mode disabled. The two workers traced near and far lighting probes. Both placements used the same probe settings. A 60 FPS request on the test display can still have intervals spaced in increments of about 8.33 ms. This test did not force the panel itself to a fixed 60 Hz.

- With fixed submission pacing and 128 rays per probe, sustained fire averaged 40.22 FPS locally and 38.93 remotely. P99 was 50 ms in both runs.
- Adaptive pacing at 60 with 128 rays reached 59.25 and 59.50 FPS. At 512 rays it reached 58.87 and 59.30 FPS. At 512 rays P99 went from 33.33 to 25.00 ms in the matched 20-second runs. Display pacing had a larger effect than probe placement.
- At a 120 FPS ceiling with 128 rays the difference was 60.72 to 62.20 FPS, with the same 33.33 ms P99. In four 30-second movement runs in local/remote/remote/local order, the placements averaged about 59.95 and 59.90 FPS with 16.67 ms P99. Shot counts differed across placements (87 versus 109), limiting the comparison.
- A separate 512-ray comparison matched all RGB pixels across six fixed captures and matched 232 physics steps. This limited check cannot establish equivalence for arbitrary scenes or dynamic latency.

This workload showed no compelling general game FPS gain. A promising job keeps a large state on each GPU, exchanges much smaller boundaries, and can tolerate the measured latency. Test misses and time to visible output as well as throughput.

## Recompute the published checks

```sh
python3 Benchmarks/plot_limits.py --check
python3 Benchmarks/plot_native.py --check
```

The replay and sweep are public. The engine, game assets, private cluster launcher and native CFD integration remain separate. The scripts check the published telemetry, frame counts, paired ratios, field encoding and plots. They cannot rerun the external application.
