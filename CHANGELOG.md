# Fluxwake Fabric releases

## Unreleased

- Added the independent Fluid Lab solver, interactive volume ray tracer, restartable snapshots and full-field replay.
- Added one-shot Thunderbolt discovery, an offline cable map, link probes and optional forwarding for one to four ranks. Physical measurements cover up to three Macs.
- Added a 15-configuration acoustic comparison and a paired TCP and RDMA workload explorer.

- Added the Pulse recorded volume viewer, native timing traces, larger CFD grids and a game display study.
- Added the runnable three-Mac parameter sweep and its raw measurements.

## 0.1.1 · 2026-12-29 · Swift toolchain compatibility

- Fixed IPv4 argument parsing in `fabric-bench` for Swift 6.3, which could infer C pointers for the address array. The wire protocol, public library APIs, kernels and transport are unchanged.
- Added an illustrated guide to task, data and pipeline parallelism. The website includes interactive chart selection and links to the original observations.
- Published two-Mac tests of inputs through 6 GiB + 1 byte and a separate MLS-MPM case study. These measurements used 0.1.0. The external particle solver and the integration harness are outside this package.

The experimental limits below still apply. Use matching versions and a trusted isolated link.

## 0.1.0 · 2026-12-29

First experimental SwiftPM release for Apple silicon Macs. The package targets macOS 26.2 and newer. Physical testing used macOS 27.3.1 on two M5 Max Macs.

- **ClusterMemoryBus** provides TCP and native Thunderbolt RDMA channels, exact receive credits, reusable registrations, window acknowledgements, snapshot leases and an independent shard queue.
- **MetalCore** provides local shared buffers, asynchronous FP32 compute and GPU staging through two fixed slabs.
- **fabric-offload** demonstrates direct, staged, resident and tile workloads. **fabric-bench** compares TCP, direct RDMA and a pinned, separately built MLX JACCL adapter.

### What the tests cover

Both Macs ran the same Release code on one Thunderbolt 5 link. Across 1,200 measured round trips, JACCL led all four tested paths. For 64 MiB each way through the FP32 kernel, TCP delivered 7.097 GB/s, direct RDMA 7.398 GB/s and JACCL 8.219 GB/s. Read [the methods and data](Benchmarks/README.md) before using those numbers.

### Compatibility and limits

Use a trusted isolated network. There is no built-in encryption or peer authentication. The verbs path uses UC with two-sided Send/Receive. A shared Metal buffer is local to one Mac. Staging adds GPU copies. Keep blocking operations off the render thread. There is no guarantee of seamless recovery after cable loss. The APIs and wire protocol can change between 0.x versions. Run matching versions on both peers.

The [earlier application studies](docs/applications.md) include slower small-grid runs, GPU contention and long frame intervals. The engine, assets, CFD solver and probe renderer are outside this release.
