<p align="center"><img src="docs/assets/fabric.jpg" alt="Fluxwake Fabric — ClusterMemoryBus and MetalCore" width="100%"></p>

# Fluxwake Fabric

**When one Mac can’t run your simulation fast enough, how can the others help?**

Fluxwake Fabric grew out of our work on [the Fluxwake game engine](docs/applications.md). We wanted two other Macs to help simulate fluids and compute indirect lighting while the main Mac kept rendering.

We extracted the code that moves data between Macs and runs Metal kernels into a standalone Swift package. In Fluid Lab, each Mac keeps its part of the sound field locally. Neighbors exchange pressure and velocity at their shared boundaries so the wave can travel across all three Macs.

<p align="center">
  <a href="https://github.com/exo-explore/exo#readme">EXO</a> lets multiple Macs run one AI model.<br>
  <strong>Fluxwake Fabric lets multiple Macs simulate one world.</strong>
</p>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/one-world.png">
  <img src="docs/assets/one-world.gif" width="100%" alt="A pressure pulse starts on the middle Mac. The three Macs exchange boundary values so the wave crosses both white seams into the outer partitions.">
</picture>

[Animation source](Tools/illustrate_wave.py) · [Run Fluid Lab on your Macs](https://latentma.github.io/FluxwakeFabric/lab.html) · [Watch a recorded three-Mac run](https://latentma.github.io/FluxwakeFabric/pulse.html)

In this CPU illustration, follow the pulse across the two white seams. Each color marks the region a different Mac computes.

In the [large three-Mac example](docs/compare.md), each Mac holds **432 MiB** of field values and sends **1.125 MiB** of boundary data per step. Previews and control messages are extra. [Measurements](docs/fluid-results.md) show **1.75×** the single-Mac update rate on the large grid. One Mac was faster on the small grid.

Fluxwake Fabric is an experimental Swift package for Apple silicon. **ClusterMemoryBus** moves data over TCP or Thunderbolt 5 RDMA. **MetalCore** manages local shared buffers and GPU work. Each Mac owns its memory. Your application decides which bytes move and when each GPU can reuse a buffer.

[简体中文](README.zh-CN.md) · [Quick start](#first-round-trip-on-one-mac) · [Parallelism](docs/parallelism.md) · [MLS-MPM](docs/mpm.md) · [GiB transfers](docs/large-transfers.md) · [Measurements](Benchmarks/README.md) · [CFD and rendering](docs/applications.md) · [Architecture](docs/architecture.md) · [FAQ](docs/faq.md) · [MIT](LICENSE)

## [EXO, MLX, JACCL or Fluxwake Fabric?](https://latentma.github.io/FluxwakeFabric/compare.html)

[EXO](https://github.com/exo-explore/exo#readme) can split a model across devices. [MLX](https://ml-explore.github.io/mlx/build/html/usage/distributed.html) offers distributed array operations. **Fabric lets a Swift + Metal application decide which buffer regions to exchange and when the GPU may reuse them.** In Fluid Lab, three Macs advance one acoustic field.

[![One task per Mac, one model across Macs, a sum across arrays and one field split into slabs](docs/assets/compare-workloads.svg)](docs/compare.md)

[Four illustrated comparisons](docs/compare.md) · [Change the cables and count bytes on 1–4 Macs](https://latentma.github.io/FluxwakeFabric/compare.html) · [Measured TCP, RDMA and JACCL results](Benchmarks/README.md)

## [Fluid Lab · Run one acoustic field on 1–4 Macs](https://latentma.github.io/FluxwakeFabric/lab.html)

[![Metal pressure waves crossing two partition boundaries](docs/assets/lab-3.jpg)](https://latentma.github.io/FluxwakeFabric/lab.html)

**Available on main.** Click to emit a wave, drag the sphere and see the field cross partitions. Install the working demo on each Mac with `bash Tools/install.sh`. Start `fluxwake-fabric worker` on each trusted peer. Run `fluxwake-fabric discover` and `fluxwake-fabric demo fluid` on the controller. Use `--nodes 1` for a solo run. Discovery finds listening peers on active Thunderbolt IPv4 links. A separate `probe` exercises both directions on each connection.

At **84.93 million cells**, three Macs reached **177.02 updates/s** against **101.07/s** locally in the unpaced solver test. The small grid ran faster locally. With a 60 Hz clock and per-step 1080p volume tracing, the largest grid had a **15.94 ms** three-Mac P99 against **13.45 ms** locally. Those are offscreen completion times. Four ranks have TCP loopback coverage. Measurements cover up to three physical Macs.

[Install and run](docs/fluid.md) · [Discovery and relay](Tools/README.md) · [All 15 configurations](docs/fluid-results.md) · [Link map](https://latentma.github.io/FluxwakeFabric/cables.html) · [TCP vs RDMA by workload](https://latentma.github.io/FluxwakeFabric/crossover.html) · [10 minutes of 60 Hz offscreen rendering](https://latentma.github.io/FluxwakeFabric/soak.html)

## [Pulse · Three Macs solve one field and the host traces the light](https://latentma.github.io/FluxwakeFabric/pulse.html)

**44.32 → 60.00 FPS** at the same 10.6 million cells and ray settings. P99 frame spacing fell from 33.33 to 16.67 ms. Each GPU exchanges boundaries with its two neighbors twice per solver step. The host traces volume rays, shadows and a floor reflection through same-step pressure samples.

[![Watch the measured replay or rotate the pressure field](docs/assets/pulse.png)](https://latentma.github.io/FluxwakeFabric/pulse.html)

[Watch and rotate in 3D](https://latentma.github.io/FluxwakeFabric/pulse.html) · [Frame timings](docs/data/live-timed.csv) · [Method and limits](docs/limits.md) · [Run a parameter sweep](Examples/ParameterSweep/README.md)

Ten seconds of viewing show **600 distinct updates** covering **2.289 ms of physical time**. Median solver-start-to-display latency was 43.65 ms on three Macs. The web demo replays measured data. The native solver and application harness are separate from this package.

At 201 million cells a separate study reached **3.13×** solver speedup and **2.48×** with distribution and collection. A fixed-payload parameter sweep ranged from **0.24× to 2.15×**. Offloading game lighting probes produced little change in total FPS.

**Three Macs, one fluid grid.** In an [earlier FP32 CFD experiment](docs/applications.md), four of eight grid shapes exceeded **2×** solver speedup. A 128 × 128 × 1,152 grid reached **2.23×** including halo traffic and **1.91×** with initial distribution and final collection. The smallest case reached only **0.49×** with those transfers.

## Should I use this?

| I want to… | Start here |
| --- | --- |
| Test peer software on one Mac | Run the TCP loopback below. No RDMA configuration needed. |
| Receive data in the same allocation a Metal kernel reads | Use direct registration in `ThunderboltChannel` and `SharedPages`. |
| Stream a matrix larger than the registration window | Use `SlabPool`. Two reusable 12 MiB slots keep registered payload memory bounded. The matrix still needs local storage. |
| Keep a large state on a worker | Send a patch, compute locally and return only a view. See the [resident and tile examples](docs/workloads.md). |
| Choose the fastest measured send/receive path | In our pair test **JACCL led all four comparisons**. It is an optional benchmark adapter. Use [upstream JACCL](https://github.com/ml-explore/mlx/tree/main/mlx/distributed/jaccl/lib) for its collective operations. |

Keep strict frame deadlines, authoritative physics and tiny dependent jobs local. A blocking transfer belongs on a dedicated owner thread. Consumers can take the newest complete snapshot with `LatestRing`. This project provides no coherent cross-machine address space, transparent memory expansion, encryption or peer authentication. **Use a trusted private link.**

## What should run in parallel?

![Separate jobs, partitions of one grid and pipeline stages use different dependencies](docs/assets/parallel-patterns.svg)

- **Two separate simulations** can run independently. Compare completed jobs per hour. A simple task queue may be enough.
- **One fluid grid** needs the right neighbors at each boundary update. Compare time to solve the same grid and check conservation.
- **Successive particle snapshots** can use a pipeline. One GPU advances the next frame while an I/O queue sends the previous output. Compare complete job times at the same output size.

[See how the patterns combine](docs/parallelism.md) · [Explore the charts](https://latentma.github.io/FluxwakeFabric/#experiments)

## First round trip on one Mac

Requirements are macOS 26.2 or newer on Apple silicon, Swift 6, a macOS SDK with `infiniband/verbs.h` and `librdma.tbd`, and Metal for the executables. The default package has no third-party dependencies. These commands build both executables and run CPU tests, including real TCP loopback.

```sh
git clone https://github.com/latentma/FluxwakeFabric.git
cd FluxwakeFabric
swift build -c release
swift test -c release
```

In two terminals at the repository root, start the listener first.

```sh
# Terminal A
"$(swift build -c release --show-bin-path)/fabric-bench" --role master --transport tcp --workload affine

# Terminal B
"$(swift build -c release --show-bin-path)/fabric-bench" --role worker --transport tcp --workload affine
```

The worker applies `y = 2x + 1` in FP32. Find `CMB_RESULT` on the master. A successful default run validates 55 complete returns including five warmups and reports 50 round-trip samples. Loopback measures one host only.

## Two Macs over Thunderbolt 5

Follow [Apple TN3205](https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt) on both Macs. Check `ibv_devices` and active ports. Assign distinct IPv4 addresses to the two ends of the direct link. Set `LOCAL_IP` and `PEER_IP` in each shell to its own address and the other end's address. Build on each Mac. The default listener is the master.

```sh
# Mac A
"$(swift build -c release --show-bin-path)/fabric-offload" --role master \
  --bind "$LOCAL_IP" --host "$PEER_IP" --port 9000 --bytes 67108864 --mode direct

# Mac B
"$(swift build -c release --show-bin-path)/fabric-offload" --role worker \
  --bind "$LOCAL_IP" --host "$PEER_IP" --port 9000 --bytes 67108864 --mode direct
```

Look for `PASS` on both ends and `mismatches=0` on the master. Repeat with `--bytes 402653196 --mode slab` on both Macs to exercise two 192 MiB windows plus 12 bytes on the tested hardware. If the listener needs to move, pass `--reverse` on **both** peers.

## A measured comparison

![64 MiB application payload throughput for TCP, direct RDMA and JACCL](docs/assets/throughput.svg)

Two M5 Max Mac Studios, one direct Thunderbolt 5 cable, 100 timed round trips per cell. Each result below is **effective GB/s** using total bytes sent and returned divided by total elapsed time. The comparison includes each path’s protocol and staging costs.

| Work per trip | TCP | Direct RDMA | JACCL |
| --- | ---: | ---: | ---: |
| 4 KiB · Echo | 0.018 | 0.024 | 0.251 |
| 1 MiB · Echo | 1.688 | 3.255 | 7.399 |
| 64 MiB · Echo | 7.924 | 8.372 | 9.372 |
| 64 MiB · Metal FP32 | 7.097 | 7.398 | 8.219 |

All three paths run the same executable and validate every returned FP32 value outside the timer. Raw timings, P50, P99, the pinned JACCL revision and the full protocol are in [Benchmarks](Benchmarks/README.md). These are application measurements on a specific pair. They do not measure model inference or all-reduce.

[Inspect all 1,200 RTT samples](docs/assets/roundtrip-distribution.svg) · [Compare large transfers with fixed staging memory](docs/large-transfers.md)

### What changed in a real application?

For [MLS-MPM particle simulations](docs/mpm.md), two Macs finished two independent jobs **1.91–1.97×** as fast as running them sequentially. In a separate test, overlapping particle snapshot sends with the next GPU frame cut whole-job time by **4.4–5.6%** versus sending the same copied snapshots synchronously.

![Measured overlap of the next GPU frame and the previous snapshot transfer](docs/assets/mpm-pipeline.svg)

In [three-Mac experiments with rendering active](docs/applications.md#what-if-the-host-also-renders), the **192³ CFD solve** reached **2.380×** under variable-rate rasterization and **2.455×** under path tracing. Each baseline ran the same renderer on the host. The fastest solver splits left the display at **96.91 FPS** and **18.11 FPS** respectively. Moving more layers off the raster host gave **119.37 FPS** at **1.962×** solver speed. These short, fixed-camera windows measure simulation and frame pacing separately.

![Selected partitions showing solver speedup, speedup with distribution and collection, presented FPS and P99 frame intervals](docs/assets/cfd-render.svg)

In a separate raster experiment, offloading two dynamic lighting volumes produced 117.06 FPS off and 117.10 FPS on. Both P99 intervals were 16.67 ms and the longest gaps became more frequent. The data do not establish an FPS improvement.

![Three-Mac CFD including a slower small-grid case and the cost of distribution and collection](docs/assets/cfd-scaling.svg)

[See the paired measurements and limits](docs/applications.md). These historical engine experiments explain where to use the libraries. The solver, game, assets and private orchestration are outside this package.

### How large a buffer can I send?

The [6 GiB + 1 B test](docs/large-transfers.md) used 1,537 chunks and 33 logical windows each way. Every returned float, tail byte and padding check passed. The two registered payload slabs stayed at 24 MiB per Mac. The input and output matrices still consumed just over 18 GiB on the master and 12 GiB on the worker. The median round trip took 1.800 seconds.

![One-way payload versus median round trip, windows and effective throughput on two M5 Max Macs](docs/assets/large-transfers.svg)

## Use the libraries in Swift

Pin the [Swift 6.3 compatibility release](https://github.com/latentma/FluxwakeFabric/releases/tag/0.1.1) with `.package(url: "https://github.com/latentma/FluxwakeFabric.git", exact: "0.1.1")` and add the two products below.

```swift
.product(name: "ClusterMemoryBus", package: "FluxwakeFabric"),
.product(name: "MetalCore", package: "FluxwakeFabric")
```

The [standalone consumer](Examples/Consumer) imports both products. Build it with `swift build -c release --package-path Examples/Consumer`. The [architecture guide](docs/architecture.md) explains send/receive ownership, credit, drain acknowledgements and what to do when a peer disconnects.

## Contributing

[Open a reproducible issue](https://github.com/latentma/FluxwakeFabric/issues/new/choose) or read [CONTRIBUTING.md](CONTRIBUTING.md). See [SECURITY.md](SECURITY.md) for private reports and [CITATION.cff](CITATION.cff) for attribution. The package is [MIT licensed](LICENSE). The optional adapter builds separately from [pinned upstream sources](Benchmarks/JACCL/README.md#source-provenance).
