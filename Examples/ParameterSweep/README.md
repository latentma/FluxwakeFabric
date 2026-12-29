# Three Macs run one parameter sweep

This is a working example of independent data parallelism with two Thunderbolt 5 links. The host solves one third of a 786,432-case nonlinear oscillator sweep and transfers the other two thirds to peers. All three GPUs run the same FP32 RK4 kernel. The steps per case change while the wire payload stays fixed.

Use three compatible Apple silicon Macs on trusted, directly connected links. Enable RDMA on each and assign different IPv4 subnets to the two host links. Each worker listens on its own local address and the host dials both. The protocol has no authentication or encryption. Use the same positive session number and port everywhere. Replace the documentation addresses below with your own.

On each Mac, in `Examples/ParameterSweep` run

```sh
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Sweep"
```

Start the first worker, the second worker and finally the host, with one command per machine.

```sh
"$BIN" worker 78042 9671 1 192.0.2.2 192.0.2.1
"$BIN" worker 78042 9671 2 198.51.100.2 198.51.100.1
"$BIN" master 78042 9671 192.0.2.1 192.0.2.2 198.51.100.1 198.51.100.2
```

A successful host prints `SWEEP_DONE 0 60` after five horizons of 12 trials each. Worker ranks print the same count. Each run alternates single-first and distributed-first, changes the inputs, compares all 12 MiB of outputs byte for byte against the single GPU and spot-checks 12 parameter records with a CPU Double calculation. Trials −2 and −1 warm up each horizon. Times include commands, transfer, computation and waiting for results. Initialization and the audits are outside the clock.

The equation is `x″ = load − kx − cv − βx³` for unit mass, initial rest and a fixed step of 1/1024. Each result stores position, velocity, sampled peak absolute displacement and integrated damping loss. The kernel uses a trapezoidal sum for loss. Longer horizons extend the simulated interval.

Read the [measurements](../../docs/limits.md) and [individual rounds](../../docs/data/sweep.csv).
