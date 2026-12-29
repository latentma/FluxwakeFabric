# Fluid Lab · A live 3D acoustic field across one to four Macs

[Six real frames and cable diagrams](https://latentma.github.io/FluxwakeFabric/lab.html) · [Measurements](fluid-results.md) · [Connection guide](../Tools/README.md) · [Source](../Sources/Fluid)

![Positive and negative wavefronts moving around a rigid sphere. The floor shows three slabs.](assets/lab-3.jpg)

The same field can run in a single Metal process, across a star, or with direct worker links. A pressure wave crosses the partitions on every route. Move the sphere or inject a pulse and all neighbors must agree on the next time step. The foreground can keep orbiting the last completed field while the solver waits for a neighbor.

This public example solves linear acoustics. [Pulse](https://latentma.github.io/FluxwakeFabric/pulse.html) is a separate recording of the earlier compressible-flow research solver. The two solvers have different physics, timing and rendering paths. The repository ships the acoustic solver and both of its shaders.

## Install once per Mac

Use Apple silicon, macOS 26.2 or later, a matching Xcode SDK with `infiniband/verbs.h` and `librdma.tbd`, and Python 3.9.6 or later. Use the current main branch. The 0.1.x archives predate the lab.

```sh
git clone https://github.com/latentma/FluxwakeFabric.git
cd FluxwakeFabric
bash Tools/install.sh
export PATH="$HOME/.local/bin:$PATH"
fluxwake-fabric doctor
```

The installer builds from source and creates a command in `~/.local/bin`. Use `PREFIX=/absolute/path bash Tools/install.sh` to change the prefix. It retains previous builds under `libexec/fluxwake-fabric`. Nothing runs at login. To use the checkout without installation, run `swift build -c release --product fabric-fluid` and substitute `Tools/fabric` for `fluxwake-fabric`. Use `python3 Tools/topology.py` for the map.

### One Mac

```sh
fluxwake-fabric demo fluid --nodes 1 --interactive --steps 0
```

Click inside the volume to add a pulse. Drag the sphere to reposition it. Drag elsewhere to orbit. Scroll to zoom. Space pauses and resumes, R resets the field and O toggles orbit. Gain changes the display only. The controller coalesces drags and applies at most one new pulse per update. Changes while paused take effect when stepping resumes.

### Two to four Macs

Connect each worker to the controller. Add cables between neighboring workers to avoid forwarding through rank 0. A direct link needs active Thunderbolt networking with a distinct IPv4 address on each end. Verify RDMA with `doctor`. Check [Apple TN3205](https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt) for system setup. Allow local network access to the tools if prompted. The project does not enable RDMA, reconfigure bridges, assign addresses or edit firewall settings.

Run this in a foreground terminal **on each worker** connected to your private test network.

```sh
fluxwake-fabric worker --steps 0
```

On the controller, inspect the routes, optionally open the offline map, then start the simulation.

```sh
fluxwake-fabric discover
fluxwake-fabric map --output /tmp/fabric-map.html
open /tmp/fabric-map.html
fluxwake-fabric demo fluid --interactive --steps 0 --size 192
```

Only run a worker on cables you trust. Discovery reports cooperating Fabric peers. Other Macs may have a live port without responding. Each worker accepts one session and exits. Discovery and map inspection leave the worker waiting. A probe or demo consumes the session. Start it again for the next run. To restrict the worker to one diagnostic session, use `worker --probe` on each worker and `probe` on the controller. That test exchanges actual known data on every negotiated direct connection, then checks eight rounds of both halos and the assembled preview without running a GPU kernel.

Use `--nodes 3 --transport rdma` to require three machines and RDMA. A missing response or an incompatible explicit choice stops setup. Automatic transport may select TCP before a session starts. The program never splices TCP into a failed RDMA step. Use `--trust` to choose a subset of cables. See [manual setup, CLI defaults and trust boundaries](../Tools/README.md).

## Repeatable tests

All controller commands below also work locally with `--nodes 1`. Start a fresh `fluxwake-fabric worker` per remote Mac for each bounded run.

```sh
fluxwake-fabric demo fluid --headless --size 192 --steps 360 --verify --output runs/closed
fluxwake-fabric demo fluid --headless --size 192 --steps 300 --verify --scripted --export-frames --output runs/images
fluxwake-fabric demo fluid --headless --size 96 --steps 40 --checkpoint-every 40 --output runs/restart
fluxwake-fabric demo fluid --nodes 1 --headless --size 96 --steps 40 --resume runs/restart/snapshot.ffw --verify
```

For 1080p rendering at every step, use `--headless --trace --hz 60 --output runs/trace` without `--export-frames`. The clock stops after the GPU finishes each image. This path performs no PNG readback.

The second command produces six 1920 × 1080 ray-traced PNG files from steps 1, 60, 120, 180, 240 and 300 and a `capture-steps.json` manifest. The scripted input applies a pressure impulse before update 11 and moves the obstacle before update 21. Export includes synchronous GPU readback and PNG encoding. Keep it separate from performance tests.

For display testing, omit `--headless`, use a visible unlocked desktop, set `--steps 600 --hz 60 --output runs/display` and leave the window unobscured. Check `shown`, the P99 gap between actual presentations, `missed` and the full `timings.json`. A display callback with zero presentation time gives no evidence of presentation. The UI can skip old snapshots. The simulation cannot skip halo exchanges. Zero FPS in a headless run means no display measurement.

## What crosses a cable

- An N × N × 1.5N periodic grid uses equal contiguous Z slabs. Choose a multiple of 48 from 48 to 384. The solver stores FP32 pressure at cell centers and three staggered FP32 face velocities. Every machine holds its own cells, including rank 0.
- The controller sends a sequence-checked input record. Pressure at the low face goes to the previous rank. Updated normal velocity at the high face goes to the next rank. Each plane costs 4N² bytes. The two phases have a data dependency. Independent direct edges run concurrently within a phase.
- Every rank supplies its portion of a 48 × 48 × 72 FP32 display volume plus timing metadata. The full preview is 663,552 bytes. This sampling never feeds back into the solver. The renderer traces a ray through signed pressure, shades the first isobar and computes light visibility, sphere and floor reflections. It uses software ray intersections in Metal.
- Each link owns four persistent 1 MiB page regions. The RDMA path registers shared Metal pages. Direct halo transfer uses the producing and consuming GPU buffers. A missing worker link requires a second transfer and a CPU copy through the controller. Preview assembly, verification and checkpoints also copy data. Ordinary TCP uses the socket stack.
- A 4-Mac direct ring needs controller links 01, 02 and 03 and worker links 12 and 23. The extra 13 link can be probed but is unnecessary for that ordering. A pure star works with relay. Every worker must reach rank 0 directly. Four-rank TCP loopback covers all eight optional worker-link combinations. Four physical Macs remain unmeasured.

## Numerical checks and limits

With grid spacing and impedance scaled to one, the Courant number is 0.36. A rigid face holds normal velocity at zero. Moving the sphere edits a voxel mask and clears newly blocked cells. This is an externally driven boundary. It does not compute rigid-body reaction forces, viscosity, shocks or a free surface.

```text
v(t+½) = v(t−½) − S grad p(t)
p(t+1) = p(t) − S div v(t+½)
E = Σ [p² + |v|² + S p div v]
```

The energy expression uses the current pressure and the preceding half-step velocity. The cross term makes it the invariant of the staggered update. For a stationary obstacle, the audit sums in Double, checks absolute integral drift divided by initial pressure L1 and relative discrete energy drift against 2e−5, and rejects nonfinite results. Pressure integral is an acoustic invariant. It does not measure the mass of a nonlinear fluid.

`--verify` gathers the final FP32 state and compares **every byte**, including the boundary cells, against an unsplit Metal replay on the controller. All input events are replayed. Driven runs omit the closed-system assertion. The verifier needs memory for the unsplit grid and a second simulation after timing stops. Different GPU or compiler arithmetic can invalidate bitwise comparability. The independent CPU test below checks the first step in Double.

```sh
Tools/fabric demo fluid --nodes 1 --headless --size 48 --steps 1 --checkpoint-every 1 --output runs/reference
python3 -IB Tests/reference.py runs/reference/snapshot.ffw
python3 -IB Tests/mesh.py
```

A failed edge invalidates the session. Restart the participants and pass the most recent complete `snapshot.ffw` to the controller with the same size. The step count specifies additional updates. The rank count can change. The file contains a checked header, the full field in global order, obstacle position, cumulative step and a SHA-256 digest. It excludes UI state and future input events. Atomic replacement protects the last complete snapshot. Recovery is explicit. It does not replace a missing worker while the simulation is advancing.

Keep results on disk when timing matters. The viewer retains up to 300,000 step records and reports evicted samples. `--hz 60` targets wall-clock updates. It neither changes the Courant number nor guarantees 60 distinct presentations per second.
