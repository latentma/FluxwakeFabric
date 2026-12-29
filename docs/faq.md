# ClusterMemoryBus FAQ

[Quick start](../README.md) · [Architecture](architecture.md) · [Security policy](../SECURITY.md)

## Can two Macs share one Metal buffer?

Each Mac has its own unified memory. ClusterMemoryBus transfers bytes into a peer's local buffer. A Swift pointer on one Mac has no meaning on another. Applications choose which regions move, when they move and which GPU consumes them.

## What workloads benefit from a second Mac?

Start with independent matrix tiles or a worker that keeps a large array resident and exchanges small updates. For example, an application can seed a simulation once, send a changed interval, execute a full local GPU step and return only a requested slice. The [resident example](../Sources/Offload/ResidentRun.swift) checks the final state against a reference.

For work on the critical path, compare a local run against the **complete** remote cycle, including transfers, queueing, computation and result adoption. Small dependent steps or repeated full-state round trips can cost more than the local work they replace.

## Can I try the package on one Mac?

Yes. Start with the TCP loopback tests in `swift test`. They exercise real sockets on one host. The package still targets macOS 26.2 or later and requires a compatible macOS SDK. Demonstrating hardware RDMA requires two supported Macs connected by Thunderbolt 5.

## How do I check Thunderbolt RDMA on macOS?

Follow [Apple TN3205](https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt) for hardware, Recovery configuration and network topology. On both peers, inspect the interfaces locally.

```sh
ibv_devices
ibv_devinfo
```

Look for an `rdma_enN` device and an active port on each end. Verify that the chosen local IPv4 address belongs to the intended Thunderbolt interface. Interface numbers can differ between Macs. A working TCP route alone does not establish RDMA availability. If cabling creates a loop, review Apple's Thunderbolt Bridge guidance before connecting all links.

## Why can an RDMA connection fail when both ports are active?

Check the matching peer addresses and port, complementary roles, listening side, byte count, rounds and registration mode. Confirm that TCP control traffic is permitted on the intended interface. Use the same revision on both ends. The native channel needs a direct link and a matching IPv4 GID. It cannot route RDMA messages through a third Mac.

## What does zero copy mean here?

Direct registration lets the controller operate on shared Metal storage without an explicit application payload copy. The slab path moves payloads with local GPU work. Both paths involve CPU control processing. Applications may also allocate inputs, validate output or copy snapshots. See [buffer ownership](architecture.md#buffer-ownership).

## How can a message exceed Apple's RDMA size limit?

The application submits one logical transfer. ClusterMemoryBus divides it into separate sends of up to 4 MiB each, below the 16,773,120-byte maximum in TN3205. Multiple batches share a logical window. The staged path reuses registered storage across windows. See [chunk, batch and window sizes](architecture.md#chunk-batch-and-window-sizes).

## How does Fabric compare with EXO and Apple's MLX?

[EXO](https://github.com/exo-explore/exo#readme) can place model shards and serve inference. [MLX distributed](https://ml-explore.github.io/mlx/build/html/usage/distributed.html) offers array communication. Fabric is for Swift + Metal programs that choose buffer ranges, exchanges and reuse points. Both EXO and Fabric can discover peers and use Thunderbolt RDMA. The [visual comparison](compare.md) separates these roles and the [interactive diagram](https://latentma.github.io/FluxwakeFabric/compare.html) counts the halo traffic of one acoustic solver.

## How does JACCL fit in?

[MLX's standalone JACCL library](https://github.com/ml-explore/mlx/blob/main/mlx/distributed/jaccl/lib/README.md) provides point-to-point operations and collectives. The optional adapter benchmarks its two-peer send and receive operations. The native channel calls Apple verbs directly. Both RDMA implementations use the same underlying Thunderbolt technology. A round-trip result says nothing by itself about all-reduce or model inference.

## How should I read a throughput number?

For a round trip sending and returning `N` useful bytes, divide `2 × N` by elapsed seconds and then by `1,000,000,000` to get decimal GB/s. Count a short tail once per direction and exclude padding. For different upload and return lengths, add their actual sizes. Report which stages the timer included and compare the same link, workload and sample window. Check high-percentile latency alongside throughput.

## Is this safe to expose to the internet?

No. Use mutually trusted peers on an isolated network. The protocols provide neither peer authentication nor encryption. See the [security policy](../SECURITY.md) before testing.

## Does the message limit cap an entire buffer?

One RDMA message is limited to 16,773,120 bytes under the conditions in [TN3205](https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt). The [multi-GiB test](large-transfers.md) moved a 6 GiB + 1 B input and result in chunks. Budget for full-size allocations on each machine in addition to staging.

## Will two Macs make one simulation twice as fast?

[Independent MLS-MPM jobs](mpm.md) nearly doubled batch throughput. Running one coupled problem requires a different test. In the [CFD study](applications.md), the smallest case ran slower on three Macs. Check the [parallelism diagrams](parallelism.md) to choose an appropriate baseline.
