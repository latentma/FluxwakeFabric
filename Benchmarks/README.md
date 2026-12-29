# TCP vs Thunderbolt RDMA vs JACCL on two Apple silicon Macs

[Raw master RTTs](data/master.jsonl) · [Worker GPU times](data/worker.jsonl) · [Summary JSON](data/summary.json) · [Swift timing code](../Sources/FabricBench/main.swift)

**JACCL delivered the lowest median round-trip time in every tested case.** The native verbs path lets the application control which shared Metal allocation is registered, when a receiver publishes it and when a writer can reuse it. That control carries synchronization cost. Select a path by the workload.

![Measured throughput of two 64 MiB round-trip workloads](../docs/assets/throughput.svg)

## Rebuild the figures

Run the following from the repository root with Python 3. The checks read local data and do not use a GPU or require network access. Omit `--check` to regenerate the corresponding files.

```sh
python3 Benchmarks/plot_compare.py --check
python3 Benchmarks/plot_latency.py --check
python3 Benchmarks/plot_applications.py --check
python3 Benchmarks/plot_mpm.py --check
python3 Benchmarks/plot_render.py --check
python3 Benchmarks/plot_large.py --check
```

## Results

Two M5 Max Mac Studio computers, 36 GiB per node, one direct Thunderbolt 5 link. Both ran macOS 27.3.1, SDK 27.3 and Swift 6.4.4 in release mode. Collected 2026-12-29. Both directions use the same link and payload size. Each row pools 100 timed round trips across two orders.

| Workload | Each way | Path | GB/s | P50 RTT ms | P99 RTT ms | Max ms | Worker GPU P50 ms |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: |
| Echo | 4 KiB | TCP | 0.018 | 0.464291 | 0.604833 | 0.630250 | — |
| Echo | 4 KiB | Direct RDMA | 0.024 | 0.366708 | 0.449708 | 0.488250 | — |
| Echo | 4 KiB | JACCL | 0.251 | 0.033333 | 0.035917 | 0.036250 | — |
| Echo | 1 MiB | TCP | 1.688 | 1.223250 | 1.474166 | 1.560958 | — |
| Echo | 1 MiB | Direct RDMA | 3.255 | 0.666292 | 0.723583 | 0.728208 | — |
| Echo | 1 MiB | JACCL | 7.399 | 0.280000 | 0.312542 | 0.313250 | — |
| Echo | 64 MiB | TCP | 7.924 | 16.952125 | 17.566375 | 17.632250 | — |
| Echo | 64 MiB | Direct RDMA | 8.372 | 16.032958 | 16.294708 | 16.366875 | — |
| Echo | 64 MiB | JACCL | 9.372 | 14.320458 | 14.333417 | 14.336250 | — |
| Affine | 64 MiB | TCP | 7.097 | 18.997167 | 19.883459 | 20.086292 | 1.196 |
| Affine | 64 MiB | Direct RDMA | 7.398 | 18.207083 | 19.139500 | 19.175500 | 1.255 |
| Affine | 64 MiB | JACCL | 8.219 | 16.380834 | 16.579625 | 16.613250 | 1.234 |

1. TCP uses the IP interface on this cable. It exchanges explicit BEGIN and DRAIN records around each payload. This is the library’s TCP path. A tuned bulk socket benchmark may give different results.
2. Native RDMA uses `IBV_QPT_UC` with preposted equal-length receives, a registered header and directly registered shared Metal allocations. TCP carries credit and drain traffic. Small payloads still pay for the control exchanges.
3. [JACCL](JACCL/README.md) runs two-rank point-to-point operations over the same device. Its upstream mesh implementation has internal staging buffers. We include its staging in the timer. This benchmark never silently switches backends.

### How much do the round trips vary?

![All 1,200 RTT samples in four panels with separate scales, grouped by transport and test order](../docs/assets/roundtrip-distribution.svg)

Each dot is one measured round trip. The two bands show the forward and reverse **test order** on the same physical link. Read the horizontal units separately for each panel. With 100 observations per row the P99 is close to the maximum, so treat these tails as sample statistics.

[Large transfers and window timing](../docs/large-transfers.md) · [MLS-MPM task and snapshot experiments](../docs/mpm.md) · [CFD and lighting probes](../docs/applications.md)

### Timing and correctness

The master starts a monotonic clock immediately before the outbound transfer and stops after the full response. Each trial has one outstanding request. The worker sends the received bytes back for **echo**. For **affine**, it submits the same Metal FP32 kernel for each transport and waits for successful completion before returning the output. The GPU column comes from worker command-buffer timestamps. It is part of the affine trip and cannot be subtracted as an estimate of wire latency.

Connection setup, allocation, registration, pipeline compilation, warmup, input generation and full CPU validation are outside each RTT. Every round uses a new pattern. The 64 MiB case permutes the signed 24-bit integer range so that an exchange of full 4 MiB chunks changes the expected output. Every input value and its affine output is exactly representable as Float. The master verifies every output bit pattern after each return, including warmups. Earlier development runs used a shorter repeating pattern. All published values use the stronger check.

For each workload we used TCP → direct RDMA → JACCL, then reversed the transport order with the **same roles**. Each run uses five warmups and 50 measured iterations. Both machines were reserved exclusively, with a clean monitoring window on each side of both passes. The archive contains only measurements and protocol metadata. Local addresses, job receipts and shell logs are excluded.

- Effective decimal GB/s = `2 × payload bytes × timed rounds / sum(RTT nanoseconds)`.
- Latency uses nearest rank over the 100 individual samples. P99 is sample 99 in ascending order. Warmups are excluded. P99 from 100 samples is sensitive to a few events.
- The timer describes an application round trip with each implementation’s own correctness guarantees. It does not isolate the controller, predict full-duplex streaming, or measure synchronization across an ML model.

## Reproduce the calculation

Python 3.10+ suffices to check the data, even on a computer without Metal.

```sh
python3 Benchmarks/report.py --check
python3 Benchmarks/chart.py
```

## Reproduce the experiment

Follow the [two-Mac setup](../README.md#two-macs-over-thunderbolt-5) on both hosts. Ensure that the two addresses route directly over the same Thunderbolt cable. Use the same release checkout on both hosts, close competing applications and keep other traffic off the link. Build the [optional upstream adapter](JACCL/README.md) from pinned, hash-checked inputs. Do not use an untrusted dylib.

```sh
swift build -c release
bash Benchmarks/JACCL/build.sh
```

The portable runner uses 24 successive TCP ports beginning with 9000. Launch the master first and start the worker within 30 seconds. Supply local and peer addresses in the opposite order on the second Mac.

```sh
# Mac A
python3 Benchmarks/run.py --role master --bind "$LOCAL_IP" --host "$PEER_IP" --out master.jsonl

# Mac B
python3 Benchmarks/run.py --role worker --bind "$LOCAL_IP" --host "$PEER_IP" --out worker.jsonl
```

Bring the two JSONL files together and run `python3 Benchmarks/report.py --master master.jsonl --worker worker.jsonl`. Output files must be new. The runner stops on the first endpoint failure. The adapter has no per-call cancellation, so a process watchdog bounds stalled peers. The public runner does not reserve your computers or monitor external GPU consumers. Record those conditions when sharing results.

To inspect one case, run `fabric-bench --help`. For example, add `--transport jaccl --jaccl-lib .build/jaccl/libFabricJACCL.dylib --workload affine --bytes 67108864` to both role commands with explicit direct-link addresses.

## Separate boundary test

The release candidate also completed three `fabric-offload` slab round trips of 402,653,196 bytes. Each side used one PD, CQ and QP, two payload registrations and a header registration over 18 epochs. All 301,989,897 FP32 outputs matched and padding was intact. This test checks reuse across logical windows. Its workload and timing protocol differ from the table above.

For scaling on three nodes and frame-deadline constraints, see the [historical application studies](../docs/applications.md).
