# How ClusterMemoryBus moves Metal buffers between Macs

Fluxwake Fabric is a Swift package for explicit, two-sided transfers between Apple silicon Macs. Each peer owns its allocation. An application can register a shared Metal buffer on each Mac, transfer a block over Thunderbolt 5 RDMA and let the receiving GPU consume the data locally. Pointers and GPU command queues stay on their original machine.

[Getting started](../README.md) · [FAQ](faq.md) · [Security model](../SECURITY.md)

## Where the work runs

| Component | Responsibility |
| --- | --- |
| [ClusterMemoryBus](../Sources/ClusterMemoryBus) | TCP and Thunderbolt channels, transfer ordering, snapshot leases and independent shard assignment |
| [CVerbsBridge](../Sources/CVerbsBridge) | Discover an active interface, establish an unreliable connected (UC) queue pair, register memory and check completions |
| [MetalCore](../Sources/MetalCore) | Allocate local shared buffers, stage larger transfers on the GPU and run example compute kernels |
| [fabric-fluid](../Sources/Fluid) | Update a 3D acoustic field, exchange pressure and velocity halos, trace the volume and verify the global field |
| [Launcher](../Tools/README.md) | Discover consenting Thunderbolt peers, plan routes and check links |
| [fabric-offload](../Sources/Offload) | Exercise GPU round trips, stateful updates and independent tiles |
| [fabric-bench](../Sources/FabricBench) | Compare TCP, the native RDMA implementation and an optional JACCL implementation |

A channel belongs to one serial I/O owner. Connection setup and transfers can block. Give each link its own owner and communicate with latency-sensitive consumers through completed snapshots.

## A Swift transfer with two peers

Call this function once on each Mac from a dedicated I/O thread. Supply that Mac's device, local Thunderbolt IPv4 address and the other Mac's address. Set `master` to `true` on just one side. This sends four bytes per round to make the ownership boundaries easy to see.

```swift
import ClusterMemoryBus
import MetalCore
import Metal

func exchangeCounters(device: MTLDevice, master: Bool,
                      local: String, peer: String) throws {
    let bytes = MemoryLayout<UInt32>.size
    let page = try SharedPages(device: device, length: bytes)
    let rounds: UInt32 = 32
    let link = try ThunderboltChannel(
        master: master, reverse: false, host: peer, local: local,
        port: 9000, bytes: bytes, rounds: rounds,
        timeoutMS: 5_000, regions: [page])

    for tick in 0..<rounds {
        if master { page.address.storeBytes(of: tick, as: UInt32.self) }
        _ = try link.transfer(pool: 0, phase: tick, sending: master)
        if !master, page.address.load(as: UInt32.self) != tick {
            throw BusError("Unexpected counter")
        }
    }
}
```

The master listens and sends. The worker connects and receives. To carry the same payload over TCP, replace `ThunderboltChannel` with `TCPChannel` on **both** peers. The return value of `transfer` measures local elapsed milliseconds, including waits for the peer. To submit `page.buffer` to Metal on the receiving side, keep it leased until the GPU finishes reading it. The [GPU round-trip example](../Sources/Offload/main.swift) shows that handoff.

## One RDMA transfer

For byte counts, individual message limits and the lifetime of the two reusable slabs, see the [multi-GiB transfer study](large-transfers.md).

[Apple TN3205](https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt) describes the supported verbs and queue limits. The [native implementation](../Sources/CVerbsBridge/Verbs.c) uses TCP for control and UC SEND/RECV for payloads. A separate [TCPChannel](../Sources/ClusterMemoryBus/TCPChannel.swift) carries both control and payload over a byte stream and needs no RDMA device.

1. **Connect once.** The peers agree on roles, message shape and registration mode. They exchange queue-pair parameters over TCP. Each side keeps its protection domain, completion queue, queue pair and local memory registrations for the session.
2. **Begin a transfer.** Both owners check phase, epoch, direction and chunk count. The receiver posts a 32-byte header receive and a payload receive for each chunk in the next batch. It then advertises the exact payload lengths over TCP.
3. **Exchange the batch.** The sender checks the credit and posts a separate header and payload SEND for each chunk. Both owners check work completions. The receiver also verifies the header and received byte count. A short final chunk transfers precisely its remaining bytes.
4. **Drain a logical window.** The receiver finishes any staged GPU writes. Both owners exchange a drain acknowledgement for the same epoch, phase and chunk span. A local SEND completion alone gives no proof that the receiver consumed the data.
5. **Continue or return.** Increment the epoch. If another window remains, exchange readiness for its span. Registrations and the connection survive the transition. After the final drain, the receiving application may submit work against the completed region.

The receive credit prevents sending ahead of posted buffers. Epoch checks catch stale or misordered metadata. Applications that need content verification must check payloads separately.

### Chunk, batch and window sizes

A full 4 MiB payload occupies 1,024 controller frames of 4,096 bytes each. Its separate header takes one more frame. Three such pairs use **3,075 frames** on a queue with 4,095 available. The implementation negotiates a batch of at most three chunks. A logical window can contain many batches.

With room for 16 registrations per direct pool and three chunks per registration, a window spans 192 MiB. Device capabilities can reduce this value. At three chunks per batch, a 64 MiB transfer on that configuration needs 16 chunks, six batches and one drain. A staged 384 MiB + 12 byte transfer occupies three windows, with just 12 bytes in the last one.

## Buffer ownership

[SharedPages](../Sources/MetalCore/Compute.swift) rounds the allocation up to a system page and checks its base address. Pass the **logical** byte length, excluding padding. Keep every backing allocation stable and disjoint for the channel's lifetime. Finish any GPU writer before sending and release earlier readers before receiving into the same region.

| RDMA mode | Registered payload | Local movement |
| --- | --- | --- |
| Direct | The application's selected regions | DMA accesses those regions directly. The transfer needs no explicit CPU copy or Metal blit. |
| Slab | Two reusable 12 MiB buffers per endpoint | The [slab pool](../Sources/MetalCore/SlabPool.swift) moves data between those buffers and the matrix on the GPU. An unaligned range uses a byte kernel where needed. |

Both modes also register a header page. The slab pool bounds registered payload storage at 24 MiB per endpoint. The application still allocates the full matrix. The device's maximum buffer length and available memory still apply.

For a consumer that may skip updates, [LatestRing](../Sources/ClusterMemoryBus/LatestRing.swift) tracks ownership independently of the network.

```text
free → producing → ready → leased → free
        ↓ cancel     ↓ replaced by a newer sequence if still unclaimed
       free         producing
```

Use a fresh ring and increasing sequence numbers per session. Reserve with `tryReserve` before writing. Publish only after verification. A consumer calling `tryLatest(after:)` can get no ticket and continue with the last usable result. Release a ticket only after the final reader finishes, including GPU completion. The ticket controls a slot, so the application must also retain the corresponding storage.

## Failure and recovery

Discard a partial result on protocol errors, peer loss or GPU failure. Retire the failed channel and avoid recycling memory while operations may still reference it. A timeout bounds specific waits. Application end-to-end deadlines also need to account for connection setup, multiple transfers, queueing and GPU work.

The [resident example](../Sources/Offload/ResidentRun.swift) can retry selected link failures by seeding a fresh session from the last verified checkpoint. [ShardQueue](../Sources/ClusterMemoryBus/ShardQueue.swift) can reassign an independent tile after a worker retires. A tile may execute twice even though only one result can commit. Replay is safe only when the operation tolerates repetition.
