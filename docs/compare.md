# EXO, MLX, JACCL or Fluxwake Fabric?

[简体中文](compare.zh-CN.md) · [Interactive guide and traffic calculator](https://latentma.github.io/FluxwakeFabric/compare.html) · [Project home](../README.md)

**Whose data do you need for the next step?** Three video clips can finish encoding independently. A wave crossing from one partition to another needs fresh values from a neighbor. That dependency determines what moves between Macs and how often.

![Three Macs can finish three jobs, serve one model, sum three arrays or advance one field](assets/compare-workloads.svg)

| Your goal | Start with | Who decides what moves? |
| --- | --- | --- |
| Encode independent clips or sweep unrelated parameters | A [task queue](parallelism.md). A familiar example is [multi-Mac transcoding in Compressor][compressor]. | Submit separate jobs and collect files or results as they finish. |
| Serve a model across devices | [EXO][exo] | EXO discovers running peers, plans model placement using the topology and serves inference requests. |
| Sum or gather arrays across processes | [Distributed MLX][mlx] | Your array program selects a group and operation. The backend exchanges data. |
| Add point-to-point or collective communication to your own program | [Standalone JACCL][jaccl] or [MPI neighborhood operations][mpi] | You organize the ranks and data. The library implements the exchange. |
| Run a GPU kernel locally | [Apple Metal][compute] | Your application allocates buffers, encodes work and synchronizes access. |
| Move selected GPU data between Swift + Metal solvers and control reuse | [Fabric Swift libraries](../README.md#use-the-libraries-in-swift) | Your solver defines partitions and phases. Fabric handles chunking, acknowledgements, buffer reuse and result leases. |

## What do the native Apple APIs provide?

![Example EXO, MLX and JACCL inference stack alongside Fluid Lab, MetalCore and ClusterMemoryBus. Both can use Metal and Thunderbolt RDMA](assets/compare-stacks.svg)

- **On one Mac** — [Metal shared storage][shared] lets the CPU and GPU access a local allocation. Each peer needs its own receive buffer. Pointers stay local.
- **Discovery** — [Bonjour and Network.framework][network] support service discovery and connections. EXO also has peer discovery and Thunderbolt RDMA. The [Fabric launcher](../Tools/README.md) looks for waiting workers on trusted Thunderbolt IPv4 links. A separate probe tests data transfer.
- **Between Macs** — [Apple TN3205][verbs] documents the low-level transport. [JACCL][wwdc] can also serve non-ML programs. Fabric calls macOS verbs directly with matched, preposted receives and TCP credit and drain messages. This repository uses JACCL only in an [optional benchmark adapter](../Benchmarks/JACCL/README.md).

The diagram groups responsibilities in one possible configuration. EXO and MLX can use other backends. Fluid Lab also works over TCP. A solver built on MPI or JACCL can exchange boundaries with its existing communication layer.

## What does the application control?

![The middle Mac sends one 576 KiB pressure plane and one 576 KiB velocity plane per update](assets/compare-faces.svg)

[Fluid Lab](fluid.md) solves linear acoustics. It partitions the grid along its depth. The middle Mac sends a pressure plane left, then an updated normal velocity plane right. The outer slabs also touch across the periodic boundary. **The solver waits for valid neighbor data. The viewer may reuse the last complete snapshot.** The two clocks can run independently.

| Per-step accounting | 384 × 384 × 576 grid, three Macs |
| --- | ---: |
| Logical state per Mac, pressure and three FP32 velocity components | 384 × 384 × 192 × 16 B = 432 MiB |
| Outgoing halos per Mac, plus as much received | 2 × 384 × 384 × 4 B = 1.125 MiB |
| Direct triangle, each send counted once | 6 planes = 3.375 MiB |
| Workers linked through host, each extra hop counted once | 8 planes = 4.500 MiB |

**0.26%** compares outgoing halo bytes with logical state on one Mac. Actual allocations include `float4` velocity storage, a mask and scratch buffers. Separately, each worker returns a 216 KiB preview plus 16 B of metadata and receives a 36 B directive. Framing, control traffic and optional snapshots add bytes. These counts follow the [field layout](../Sources/Fluid/Wave.swift) and [exchange code](../Sources/Fluid/Mesh.swift). Try a different grid or cable layout in the [calculator](https://latentma.github.io/FluxwakeFabric/compare.html).

## What have we measured?

![JACCL led the 4 KiB echo latency and 64 MiB echo and affine throughput comparisons. Each bar pools 100 round trips](assets/compare-evidence.svg)

**Transport.** JACCL had the lowest median round-trip latency on all four tested workloads using the same Thunderbolt 5 link between two M5 Max Mac Studios. The chart selects three. For a 64 MiB echo, effective throughput was 9.372 GB/s for JACCL, 8.372 for Fabric RDMA and 7.924 for Fabric TCP. We divide payload in both directions by cumulative round-trip time. Staging and synchronization differ. See [method and full results](../Benchmarks/README.md).

**Application.** The large grid ran at 101.07 updates/s on one Mac and 177.02 on three directly connected Macs, a **1.75×** speedup. In a separate 60 Hz offscreen ray-tracing test, one Mac had a lower P99 of **13.453 ms** versus **15.939 ms** for three. See [both experiments](fluid-results.md).

EXO inference was outside these tests. To compare inference, hold weights, quantization, context and concurrency fixed and measure time to first token, tokens/s and memory. Point-to-point GB/s cannot predict those results.

[Run on 1–4 Macs](fluid.md) · [Limits](limits.md) · [Rebuild the diagrams](../Benchmarks/plot_compare.py)

[exo]: https://github.com/exo-explore/exo#readme
[mlx]: https://ml-explore.github.io/mlx/build/html/usage/distributed.html
[jaccl]: https://github.com/ml-explore/mlx/blob/main/mlx/distributed/jaccl/lib/README.md
[wwdc]: https://developer.apple.com/videos/play/wwdc2026/233/
[compute]: https://developer.apple.com/documentation/metal/performing-calculations-on-a-gpu
[shared]: https://developer.apple.com/documentation/metal/mtlstoragemode/shared
[verbs]: https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt
[network]: https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api
[mpi]: https://docs.open-mpi.org/en/main/man-openmpi/man3/MPI_Neighbor_alltoallw.3.html
[compressor]: https://support.apple.com/en-us/101648
