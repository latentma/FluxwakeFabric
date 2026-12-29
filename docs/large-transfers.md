# Can one Mac send a 6 GiB Metal buffer over Thunderbolt RDMA?

**Yes.** On two M5 Max Macs we sent **6 GiB + 1 byte** to the other GPU, applied an FP32 transform and returned the entire result. Each direction used 1,537 payload chunks and 33 logical windows. The receiver checked all 1,610,612,736 floats and the tail byte per round. The median round trip was **1.800 seconds**. This is useful for batch work. A 120 Hz renderer would wait about 216 frames if it blocked for that result.

[Raw rounds](data/large-rounds.csv) · [Paired window times](data/large-switches.csv) · [Resource counters](data/large-resources.csv) · [Recompute](../Benchmarks/plot_large.py)

![Multi-GiB round trips with two fixed 12 MiB registered payload slabs per Mac](assets/large-transfers.svg)

## Five sizes that mean different things

| Quantity | Value on this setup | Meaning |
| --- | ---: | --- |
| Maximum message | 16,773,120 B | [Apple TN3205](https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt) specifies a maximum of 4,095 work requests. Each controller frame carries up to 4,096 B. Queue depth can lower the ceiling. |
| Maximum memory region | 16,384,000 B | Value reported by these devices. Registration and message limits are separate. |
| Payload chunk | 4 MiB | One two-sided SEND matches a preposted receive of exactly the same length. The header uses a separate pair. The tail uses the remaining byte count. |
| Registered payload | 2 × 12 MiB per Mac | Each slab holds up to three chunks. A separate small registration holds headers. Local GPU blits move the payload to and from the slabs. |
| Logical window | 192 MiB here | After 48 full chunks, both peers drain and acknowledge the same window before the next begins. The connection and registered slabs survive the transition. |

The [implementation](../Sources/CVerbsBridge/Verbs.c) negotiates the window. A window is an ordering boundary. The slabs can cycle repeatedly within one window. With a 6 GiB + 1 B input, the final byte starts window 33, exercising a one-byte tail above the 32-bit byte-offset range.

**24 MiB only counts registered payload memory on one peer.** The affine demo also allocates a page-rounded input and two result buffers on the master, an input and one result on the worker, plus Metal and process overhead. For the largest case those matrices occupy just over **18 GiB** and **12 GiB** respectively. Both the system working set and [maxBufferLength](https://developer.apple.com/documentation/metal/mtldevice/maxbufferlength) matter. The affine kernel uses a 32-bit element count. Six GiB plus one byte is the largest input tested here. We did not search for an allocation failure or a maximum sustainable rate.

## All measured sizes

Two 36 GiB M5 Max Mac Studio systems, macOS 27.3.1, Swift 6.4.4, SDK 27.3. One direct Thunderbolt 5 link. Each ran a fresh Release build of [0.1.0](https://github.com/latentma/FluxwakeFabric/tree/0.1.0) on 2026-12-29. Each size used one session with three consecutive rounds including the first. No discarded warmups. Transfer times and GPU times are separate medians in milliseconds. Dividing payload by the median will give a different rate.

| One way | Up | GPU kernel | Back | RTT | Check after RTT | Effective GB/s |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 GiB + 2 B | 129.71 | 6.44 | 141.31 | 277.45 | 103.98 | 7.417 |
| 2 GiB + 1 B | 256.78 | 11.76 | 285.42 | 554.00 | 207.79 | 7.336 |
| 4 GiB + 3 B | 581.74 | 22.49 | 571.28 | 1,175.62 | 413.98 | 7.100 |
| 6 GiB + 1 B | 859.76 | 36.36 | 869.47 | 1,799.51 | 626.50 | 6.974 |

RTT starts just before upload and ends after the receive returns on the master. It includes the transfer protocol, blits, dispatch and kernel. Allocation, connection setup, input generation, final result verification and the post-validation timing exchange are outside RTT. The GPU column is the worker's kernel time. The CSV also reports dispatch wall time. For each row, effective GB/s equals **twice the logical input bytes times three, divided by the sum of all RTTs in seconds and by 10⁹**. This counts useful data. Protocol bytes are excluded.

Across 12 round trips, **83,751,862,314 logical bytes** moved in both directions combined. The master checked all returned FP32 values against `2x + 1` and all remaining bytes against the XOR tail rule. Both peers checked padding. No mismatch was observed. A larger input made the total wait much longer even with sub-millisecond median window transitions.

| Input | Chunks one way | Windows one way | Paired transitions in 3 RTTs | Sender P50 ms | Sender P99 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 GiB + 2 B | 257 | 6 | 30 | 0.415 | 0.750 |
| 2 GiB + 1 B | 513 | 11 | 60 | 0.417 | 0.695 |
| 4 GiB + 3 B | 1,025 | 22 | 126 | 0.423 | 0.454 |
| 6 GiB + 1 B | 1,537 | 33 | 192 | 0.420 | 0.477 |

Each transition has a sender and receiver measurement, yielding **408 transitions and 816 local observations**. Durations run from old-window completion through drainage and next-window readiness. Use a single endpoint's clock. Never add the peer durations. P99 uses nearest rank. A short series can make P99 the maximum. Each peer reported one PD, CQ and QP, two payload registrations and one header registration per session. The largest session performed 3,078 local GPU copies on each end. This is a staged transfer with zero CPU payload staging.

## Repeat on your pair

[Set the two link addresses](../README.md#two-macs-over-thunderbolt-5). Start with a smaller buffer. Set `ROLE=master` on the listener and `ROLE=worker` on its peer. Use the same size on both. For the exact transport build, check out the `0.1.0` tag and build only `fabric-offload`.

```sh
swift build -c release --product fabric-offload
BIN="$(swift build -c release --show-bin-path)/fabric-offload"
"$BIN" --role "$ROLE" --bind "$LOCAL_IP" --host "$PEER_IP" --port 9000 \
  --workload affine --mode slab --bytes 1073741826 --rounds 3 --timeout-ms 60000
```

Other byte counts were `2147483649`, `4294967299` and `6442450945`. Use a fresh session per size. Check both `PASS` lines, `padding=ok`, `mismatches=0` and the registration counts before interpreting the timings. Run `python3 Benchmarks/plot_large.py --check` from the current documentation checkout to audit the published CSVs. The documentation and CSVs were added after the 0.1.0 tag.
