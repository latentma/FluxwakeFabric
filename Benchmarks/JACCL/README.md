# JACCL benchmark adapter

This optional adapter lets `fabric-bench` call the [standalone JACCL library from MLX](https://github.com/ml-explore/mlx/tree/dc57a4699930bb992b7add01b652207a27971dea/mlx/distributed/jaccl/lib). The comparison uses a two-rank mesh with one Thunderbolt wire and blocking `Group::send` and `Group::recv` calls. The ClusterMemoryBus and MetalCore libraries have no JACCL dependency.

## Build on each Mac

Use Apple silicon, macOS 26.2 or later, a corresponding SDK with the verbs headers, and a direct Thunderbolt 5 connection with RDMA enabled on both Macs. Check each end with `ibv_devices`. See [Apple TN3205](https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt) for setup and hardware limits.

From the repository root run the following commands.

```sh
bash Benchmarks/JACCL/build.sh
nm -gU .build/jaccl/libFabricJACCL.dylib
```

The script downloads the pinned files, verifies every entry in [sources.sha256](sources.sha256), and compiles the five standalone translation units with Apple Clang, C++20, `-O3` and `-DNDEBUG`. It runs an ABI test with invalid parameters before placing the library in `.build/jaccl/`. This test opens no sockets. The build needs neither Python MLX nor CMake. It must be repeated after `swift package clean` removes the output.

For an offline build, copy the files named in the manifest to a directory using the manifest's relative paths. Set `FF_JACCL_SOURCES` to that directory and invoke the same script. The script verifies the same hashes.

## Run the comparison

Use the [two-Mac benchmark instructions](../../README.md) on a trusted, isolated link. Keep sizes, warmup, number of iterations, direction and workload identical on both peers. Launch the listener first. The peer retries its initial TCP connection only a few times. Check the process exit codes and verify the **returned data** for each workload.

- Rank zero binds the supplied TCP coordinator address. Both ranks use that same address and port for setup. The choice of listener is independent of which peer starts sending the measured payload.
- Each Mac supplies **its own** direct-link IPv4 address or local `rdma_enN` name to the adapter. On IPv4 input the adapter maps the active `enN` interface to its RDMA device. Device numbers can differ across machines. Do not use an aggregate bridge address.
- JACCL exchanges connection metadata over TCP and carries payloads with RDMA. A missing device or initialization error fails the run. There is no TCP fallback.
- The adapter passes the application buffer pointer to the library. [JACCL's mesh implementation](https://github.com/ml-explore/mlx/blob/dc57a4699930bb992b7add01b652207a27971dea/mlx/distributed/jaccl/lib/jaccl/mesh_impl.h#L789-L888) stages payloads in registered send and receive buffers. The [buffer size selection](https://github.com/ml-explore/mlx/blob/dc57a4699930bb992b7add01b652207a27971dea/mlx/distributed/jaccl/lib/jaccl/rdma.h#L45-L56) varies by OS version and message size.
- Use full round-trip timings. Internal staging, flow control and completion semantics differ across transports. Results describe these application paths and do not measure all-reduce or MLX model inference.

## ABI and lifetime

[FabricJACCL.h](FabricJACCL.h) declares the C interface for the Swift dynamic loader. A null handle or a transfer result of `-1` indicates failure. Read `ff_jaccl_error()` on the calling thread immediately. Use `ff_jaccl_revision()` to identify the pinned MLX commit. Keep the library loaded, use each handle on one thread, and keep every buffer valid and free of concurrent writers until the operation finishes. Wait for the GPU before sending its output.

Match every send with an equal-size receive in the same order. The API has no per-call deadline. Bound both peer processes externally and discard partial results on a timeout or error. Only close an idle handle. Never unload the library to interrupt an in-flight operation. Follow the [security policy](../../SECURITY.md).

## Source provenance

| Component | Version | License |
| --- | --- | --- |
| JACCL from MLX | [dc57a46999](https://github.com/ml-explore/mlx/commit/dc57a4699930bb992b7add01b652207a27971dea) | [MIT](https://github.com/ml-explore/mlx/blob/dc57a4699930bb992b7add01b652207a27971dea/LICENSE) |
| JSON for Modern C++ | [v3.11.3](https://github.com/nlohmann/json/tree/v3.11.3) | [MIT](https://github.com/nlohmann/json/blob/v3.11.3/LICENSE.MIT) |

The source tree contains adapter code and digests. The build copies both upstream license files alongside the dylib. Keep those notices with any redistributed build.
