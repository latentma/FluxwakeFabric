# Choosing a workload

[Two-Mac setup](../README.md#two-macs-over-thunderbolt-5) · [Performance evidence](../Benchmarks/README.md) · [Application limits](applications.md)

[Task, data and pipeline parallelism](parallelism.md) · [Particle snapshots](mpm.md) · [Multi-GiB transfers](large-transfers.md)

## Start with the dependency

A useful worker owns enough state to finish multiple operations before the host needs the answer. Estimate the bytes in both directions, add compute time and synchronization, then measure the latency to the point where the result is actually consumed. Compare that with the time saved locally.

| Pattern | Good first experiment | Watch for |
| --- | --- | --- |
| Independent tiles | Matrix transforms, offline parameter sweeps, independent bake regions | Make retries idempotent. Large returned arrays can dominate. |
| A long-lived state | Update one range and retrieve a view | Checkpoint state before promising recovery. Keep the full audit. |
| Neighbor-dependent cells | Compute interior cells while halo transfers run | Never advance a boundary using a missing neighbor. Tiny grids can slow down. |
| Asynchronous rendering | Use a valid snapshot until a new lighting field is complete | Account for stale results, CPU adoption, presentation and GPU contention. |
| Latency-critical interaction | Run locally and make remote output optional | A single 120 Hz frame lasts 8.33 ms. Even a 64 MiB echo exceeded it here. |

## Run the RDMA examples

Run one process on each Mac. Set `ROLE` to `master` on one and `worker` on the other. Use each Mac's own `LOCAL_IP` and the other Mac's `PEER_IP`. The master listens first. Use matching flags on both peers.

```sh
BIN="$(swift build -c release --show-bin-path)/fabric-offload"
"$BIN" --role "$ROLE" --bind "$LOCAL_IP" --host "$PEER_IP" --port 9000 \
    --workload delta --bytes 67108864 --patch-bytes 65536 --rounds 120 --hz 0
```

The [resident example](../Sources/Offload/ResidentRun.swift) initializes a worker matrix, applies a deterministic FP32 update and checks a final readback. The demo’s clock is a polling consumer. It does not measure frames presented to a screen.

| Mode | What changes |
| --- | --- |
| `affine` | Transfers the entire array for one GPU pass. Use `--mode direct` or `--mode slab`. |
| `dense` | Transfers dense state each step as a reference. |
| `staged` | Updates a range using staging copies. |
| `delta` | A small patch and result can use the registered slots directly. |
| `tiles` | Assigns independent jobs across one or two peers with `--policy pull` or `--policy fixed`. |

For a second direct link, add `--peer2 "$SECOND_LOCAL_IP,$SECOND_PEER_IP,9001"` on the master. Set `--link 2 --port 9001` with the matching bind and host on the second worker. Each connection has its own owner thread. Use a resident or tile workload and set `--bytes` per shard. The example supports up to two workers. Neither the library nor this example discovers or provisions machines for you.

## Limitations

Use an isolated, trusted network. UC transport requires application-level error handling. A failed transfer invalidates the partial result. A new connection alone cannot restore lost application state. Independent work may be reissued after failure, so avoid non-idempotent external effects. Physical cable removal, unattended recovery and production multi-tenant deployments have not been qualified. See [the buffer lifetime rules](architecture.md#buffer-ownership).
