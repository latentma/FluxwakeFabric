# Run the fluid demo on one to four Macs

`Tools/fabric` finds **waiting Fabric workers** over direct Thunderbolt cables, negotiates a common transport and launches the locally built `fabric-fluid` executable. One Mac controls the run. Each worker accepts a single job, then exits. The launcher uses Python 3.9.6 or later and its standard library.

Use only isolated cables between Macs you control. Starting a worker grants a connected peer permission to run this demo on your Mac. The protocol has no encryption or peer authentication. See [trust and privacy](#trust-and-privacy).

## Build once on each Mac

Use the same trusted revision on each Apple silicon Mac. The package needs macOS 26.2 or later and an SDK with the verbs headers and `librdma`. From the project root, run

```sh
swift build -c release --product fabric-fluid
Tools/fabric doctor
```

`doctor` reports the SDK, local build, active private IPv4 interfaces and RDMA readiness. It sends no discovery packets. To see addresses locally, add `--show-addresses`.

### Optional user installation

To install the `fluxwake-fabric` command, run `bash Tools/install.sh` from the package root on each Mac. The default executable is `$HOME/.local/bin/fluxwake-fabric`. Use that path in place of `Tools/fabric` in the examples below. The installer builds a local copy. You still start each worker yourself.

To generate a private, standalone HTML map of the discovered cables without launching the solver, use

```sh
"$HOME/.local/bin/fluxwake-fabric" map --output topology.html
```

In a source checkout, the equivalent command is `python3 -IB Tools/topology.py --output topology.html`. Add `--input report.json` to render a saved `discover --json` result offline.

## Try it

**One Mac.** Force local execution with no launcher networking. The second command opens a continuous interactive session.

```sh
Tools/fabric demo fluid --nodes 1 --size 96 --steps 120 --headless --verify
Tools/fabric demo fluid --nodes 1 --interactive --steps 0
```

**Two to four Macs.** Connect every worker directly to the controller. Additional cables between workers can carry halo traffic directly. Once each cable has active private IPv4 addresses at both ends, run this command on **each worker**.

```sh
Tools/fabric worker
```

On **the controller**, run

```sh
Tools/fabric discover
Tools/fabric discover --json
Tools/fabric demo fluid --headless --verify --size 192 --steps 600
```

Discovery leaves the workers waiting. Each demo consumes one worker invocation per participant. Restart the workers before another demo or probe. The default `--nodes auto --transport auto` selects every eligible controller cable and prefers RDMA when all selected endpoints report readiness.

To insist on exactly three Macs and RDMA, start the workers again and run

```sh
Tools/fabric demo fluid --nodes 3 --transport rdma --headless --verify
```

This requires exactly two responding workers with compatible links. If more workers reply, choose a subset with [explicit trust](#select-specific-cables). An unavailable RDMA endpoint stops the launch.

### Verify the links before running a simulation

Discovery checks the setup protocol and endpoint declarations. A probe goes further by launching the native data path and exchanging validation data and halos in CPU memory. A probe uses size 48 and eight steps, runs headless and writes no output directory. It does not benchmark the GPU.

Start one worker per remote Mac. Use `--probe` to limit a worker to link tests.

```sh
Tools/fabric worker --probe
```

Run this on the controller. Use `--transport rdma` to require RDMA or `--transport tcp` to check TCP specifically.

```sh
Tools/fabric probe --nodes auto
```

### Practice the handoff on one Mac

For two local TCP ranks, start the first terminal with

```sh
Tools/fabric worker --loopback
```

In a second terminal run

```sh
Tools/fabric discover --loopback
Tools/fabric demo fluid --loopback --nodes 2 --size 96 --steps 120 --headless --verify
```

Use `--nodes 1` for a single-process performance baseline.

## How discovery works

1. The launcher reads `networksetup -listallhardwareports` and `ifconfig -a`. By default it selects active physical Thunderbolt `enN` ports with a private IPv4 or IPv4 link-local address. Wi-Fi, Ethernet, bridges and VPNs are outside automatic discovery. An interface name alone cannot establish that it is Thunderbolt.
2. On a /30, /31 or explicit point-to-point path, discovery uses unicast to the unique neighbor. For a wider /16 through /29, including automatically assigned link-local /16 addresses, it sends a Fabric service query to `239.255.70.87` with TTL 1 on that specific Thunderbolt interface. Only waiting workers on that cable should reply. There is no subnet sweep, account lookup or system configuration change.
3. Workers exchange short-lived identifiers on their other selected cables. The controller accepts a worker-to-worker edge only when both ends report matching identifiers and reciprocal addresses. It assigns anonymous ranks to maximize the number of adjacent, directly connected simulation partitions. A worker can pin its own rank.
4. `ibv_devices` and `ibv_devinfo -v` must show the matching `rdma_enN` device, an active port and the selected IPv4 GID. Automatic transport chooses RDMA only if every used edge qualifies at both ends and all workers allow it. Otherwise it announces TCP when permitted. A forced transport never switches silently. A subsequent native connection failure ends the session.
5. A one-shot TCP handshake checks the fixed workload and trusted endpoints before launch. Discovery alone cannot prove that the native data path works. Use `probe` to test it.

### Read the topology

| Cables | Report | Halo route |
| --- | --- | --- |
| Controller alone | `local` | In one process |
| Controller and one worker | `direct` | Over their cable |
| Three Macs with all three cables | `direct` | Each rank talks directly to its two neighbors |
| Four Macs with controller spokes and worker path 1–2–3 | `direct` | The 1–3 cable is optional |
| Three or four Macs missing adjacent worker cables | `relay` | Rank 0 relays only the missing halo exchanges |
| Missing required controller-to-worker connection | `incomplete` | Launch stops. Start the missing worker or select fewer cables explicitly |

A star with no worker-to-worker cables works through the controller. Relaying can increase controller traffic and latency. A chain without a direct controller link to every worker is unsupported. Four Macs require three direct worker links on the controller.

`discover --json` reports local interfaces, anonymous workers, endpoint RDMA states, direct and relayed edges, fully connected triangles, missing replies, available transports, warnings and errors. A missing, optional non-neighbor edge appears as `unused`. An incomplete selection returns a nonzero exit code. If no eligible controller ports exist, automatic demo mode announces a single-Mac run. If ports exist but any selected worker does not answer, `--nodes auto` refuses to shrink the job.

With an explicit `--nodes 2`, `--nodes 3` or `--nodes 4` and **no** `--trust`, a run can proceed when the number of replies exactly matches the requested worker count. For example, if the controller has two active cables and only one worker is waiting, `Tools/fabric probe --nodes 2` selects that worker. A warning names the unanswered interface and `discover --nodes 2 --json` preserves it in `unanswered`. Too many replies, too few replies or duplicate workers stop the launch. An explicit `--trust` list always requires every listed controller cable to answer.

## Select specific cables

Check each cable locally with `Tools/fabric doctor --show-addresses`. An explicit `--trust` list replaces the automatic selection. Only specify isolated links you control. A named `enN` can also be a Wi-Fi interface. Broader subnets on non-Thunderbolt ports require a pinned address pair.

| Selection | Example |
| --- | --- |
| One interface | `--trust en4` |
| A specific local address on a multi-address interface | `--trust "$LOCAL_IP"` |
| A pinned peer on the same subnet | `--trust "$LOCAL_IP,$PEER_IP"` |
| Two cables | `--trust en4 --trust en5` |

Repeat once per selected cable. On workers, put the controller-facing cable **first**. Reverse the local and peer addresses on the other end of a pinned link. For example, if the controller uses `en4` and `en5` and each worker reaches the controller via its own `en4`, the following commands select a three-Mac star.

```sh
# Each worker
Tools/fabric worker --trust en4

# Controller
Tools/fabric discover --trust en4 --trust en5
Tools/fabric demo fluid --nodes 3 --trust en4 --trust en5 --headless --verify
```

To add a direct edge between those workers, also select that interface on **both** workers. Replace these example names with the actual names on each Mac.

### Manual map when discovery is unavailable

Use a fresh positive 64-bit session number on every rank and start workers first, highest rank first. Use matching nodes, transport, port, size, steps and verification flags. Manual mode bypasses discovery and the setup handshake. Select `--transport rdma` explicitly on every rank to require it. Manual `auto` uses TCP because remote capabilities are unknown.

For two Macs, set `A` to the controller address and `B` to the worker address in both shells.

```sh
# Worker
Tools/fabric worker --nodes 2 --rank 1 --trust "$B,$A" --links "0-1=$A,$B" \
  --session 482017 --transport tcp --size 96 --steps 120 --verify

# Controller
Tools/fabric demo fluid --nodes 2 --trust "$A,$B" --links "0-1=$A,$B" \
  --session 482017 --transport tcp --size 96 --steps 120 --verify --headless
```

For three or four Macs, pass the same quoted map with `--links "$LINKS"` on every rank. Each pair lists the lower rank's address first. Use different addresses for each endpoint. Omit absent worker edges. Each Mac must trust precisely its local pairs. A four-Mac example with a direct ring uses

```sh
LINKS="0-1=$A,$B;0-2=$C,$D;1-2=$E,$F;0-3=$G,$H;2-3=$I,$J"
```

| Rank | Local selection for this example |
| --- | --- |
| 0 | `--trust "$A,$B" --trust "$C,$D" --trust "$G,$H"` |
| 1 | `--rank 1 --trust "$B,$A" --trust "$E,$F"` |
| 2 | `--rank 2 --trust "$D,$C" --trust "$F,$E" --trust "$I,$J"` |
| 3 | `--rank 3 --trust "$H,$G" --trust "$J,$I"` |

## Timing, checkpoints and frame export

Use `--hz` on the controller for a rate from 0 through 240. Pass a positive `--checkpoint-every N` with a new local output directory. To resume, use a compatible checkpoint and the same grid size. The controller redistributes the full field. File paths stay local.

```sh
Tools/fabric demo fluid --nodes 1 --headless --hz 60 --size 96 --steps 120 \
  --checkpoint-every 60 --output runs/checkpoints

Tools/fabric demo fluid --nodes 1 --headless --size 96 --steps 120 \
  --resume runs/checkpoints/snapshot.ffw --output runs/resumed

Tools/fabric demo fluid --nodes 1 --headless --size 96 --steps 120 \
  --scripted --export-frames --output runs/frames
```

Frame export requires a headless controller with an output directory and at least six steps. To run a headless ray-tracing test, use `--trace` instead of `--export-frames`. It requires `--output` and `--headless`. Workers never receive controller file paths or either rendering flag.

```sh
Tools/fabric demo fluid --nodes 1 --headless --size 96 --steps 24 --trace --output runs/trace
```

## Limits and troubleshooting

- The default grid size is 192 and the run length is 600 steps. Supported sizes are 48 through 384 in increments of 48. Finite runs support 1 through 5,400,000 steps.
- Workers run headless. Only the controller accepts `--interactive` and `--scripted`. To run indefinitely, explicitly set `--steps 0` on each worker and `--interactive --steps 0` on the controller. A worker can restrict `--size`, `--steps`, `--session`, `--rank`, `--nodes` or `--transport`, or require `--verify`. A regular worker with incompatible restrictions will reject a probe.
- Use `--output DIR` locally on each Mac that should save output. Use separate new directories for each rank and run.
- Set the same base `--port P` from 1025 through 65529 on all Macs. The default is 9000. Automatic setup uses UDP P and TCP P+6. Native links 0–1, 0–2, 1–2, 0–3, 1–3 and 2–3 use TCP ports P through P+5 in that order. The higher rank listens. Check local network permission and firewall rules for the intended interfaces.
- The startup `--timeout` accepts 1–3600 seconds. It defaults to 8 on the controller and 300 on workers. A crash during the final start can leave some ranks running. Stop your own remaining ranks and start a fresh session.
- If several local addresses share an interface or the cable uses a wider subnet with blocked multicast, pin exact addresses. Separate subnets per cable make routing easier to diagnose. If macOS only reports a bridge, check the underlying direct interfaces before trying distributed execution.
- Run the CPU-only launcher tests with `python3 -IB -W error Tools/test_fabric.py`. The only IP sockets opened by these tests use loopback.

## Trust and privacy

The [security policy](../SECURITY.md) applies to both setup and payloads. Tickets, session numbers and temporary worker identifiers check protocol state. They cannot authenticate a peer. A connected controller can use GPU time and memory on a waiting worker within its selected limits. Trust only the intended cables, use `worker --probe` for CPU-only checks and leave no unattended service on an untrusted network.

Workers accept a fixed configuration and an endpoint map. They cannot receive a command, path, executable, package or source file. The default discovery report omits IP addresses and worker tickets. `--show-addresses` reveals addresses. The protocol itself exchanges endpoint details, and the native application may include addresses in diagnostics. Redact private details before sharing logs.
