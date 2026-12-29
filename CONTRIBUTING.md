# Contributing to Fluxwake Fabric

A tiny reproducer, a careful negative result, or a clearer explanation of a Metal buffer lifetime is welcome. You can contribute without owning a pair of Thunderbolt 5 Macs.

## Find the right starting point

- For setup questions, check the [FAQ](docs/faq.md). For unexpected behavior, open a bug report with the smallest input that fails.
- To change a wire format, buffer ownership rule, or public API, describe the use case and compatibility plan in a proposal first. The [architecture guide](docs/architecture.md) maps the boundaries.
- For performance data, use the benchmark report form. A slower run can teach us as much as a faster one.
- For a possible security issue, follow [SECURITY.md](SECURITY.md) privately.

## Check a change

Use an Apple silicon Mac and a Swift toolchain with the macOS 26.2 or newer SDK. Confirm that the active SDK includes the RDMA headers and library stub. Run from the repository root.

```sh
swift --version
xcrun --sdk macosx --show-sdk-version
swift build -c release
swift test -c release
git diff --check
```

Keep the Swift package buildable without the optional JACCL benchmark dependency. Follow the style of nearby code. Include a focused regression test when fixing a bug. Describe any tests that require equipment you do not have.

| If you touch | Useful evidence |
| --- | --- |
| TCP framing | Loopback round trip, mismatched lengths and a closed peer |
| RDMA windows | One exact boundary, one short tail, a stale acknowledgement and reuse across rounds |
| Metal buffers | Results checked byte for byte, padding preserved, and a delayed consumer holding a slot |
| Resident state | Stale session, wrong tick and an independent full-state check |
| Timings | Same payloads and link on both paths, complete sample counts and exact clock boundaries |

Run Metal validation separately from timed measurements. Record whether a test used real hardware, loopback, or synthetic results. Never claim a physical transport was tested based on a build or loopback result.

## Open a pull request

Keep one change per pull request and explain how someone can reproduce it. Identify any new copy, allocation, synchronization point or protocol incompatibility. Use synthetic data. Remove machine identifiers, network addresses, local paths and credentials from logs and screenshots. Omit build products and private captures.

Only contribute material you have the right to share under the [project license](LICENSE). Include attribution and license terms for any proposed third-party code. Follow the [code of conduct](CODE_OF_CONDUCT.md).
