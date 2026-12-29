# When is a second Mac faster?

[Explore all 20 settings](https://latentma.github.io/FluxwakeFabric/crossover.html) · [Raw samples](data/pairs.csv) · [Recompute the comparison](../../Benchmarks/plot_crossover.py)

This paired Metal benchmark varies both the number of independent trajectories and the work per trajectory. **One Mac runs every trajectory. Two Macs each run half.** The host submits its half before sending the other half to the worker. The timer stops once the host has both outputs. One run used an M5 Max MacBook Pro and an M5 Max Mac Studio with one direct Thunderbolt 5 cable and macOS 27.3.1. Both the TCP and RDMA paths used that link.

## Observed speedups

Each cell is the median of six **single time ÷ dual time** ratios. Higher is faster. A ratio under 1 means distributing the work took longer. The amount shown is the remote input sent **each way**, with an equally sized result returned. Columns give RK4 steps per trajectory.

| Transport | Payload each way | 16 | 128 | 512 | 2,048 | 8,192 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| TCP | 64 KiB | 1.16× | 0.45× | 0.60× | 0.71× | 0.60× |
| TCP | 1 MiB | 0.33× | 0.38× | 0.74× | 0.56× | 0.76× |
| TCP | 4 MiB | 0.24× | 0.47× | 0.52× | 0.61× | 1.30× |
| TCP | 16 MiB | 0.13× | 0.43× | 0.40× | 0.77× | 1.30× |
| Direct RDMA | 64 KiB | 0.93× | 0.35× | 0.48× | 0.65× | 0.55× |
| Direct RDMA | 1 MiB | 0.46× | 0.48× | 0.87× | 0.56× | 0.75× |
| Direct RDMA | 4 MiB | 0.53× | 0.70× | 0.76× | 0.79× | 1.55× |
| Direct RDMA | 16 MiB | 0.23× | 0.71× | 0.62× | 1.26× | 1.43× |

At [16 MiB and 2,048 steps](https://latentma.github.io/FluxwakeFabric/crossover.html?kib=16384&steps=2048), one Mac took 22.604 ms, TCP 27.808 ms and direct RDMA 18.108 ms by median wall time. Direct RDMA won six of six pairs against the single GPU. TCP won none. Increasing to 8,192 steps made both distributed paths faster in all six trials.

The much smaller 64 KiB, 16-step TCP case crossed 1× too, but won only four of six trials. Ratios ranged from 0.41× to 1.29×. Six pairs in one session are sensitive to host scheduling and GPU occupancy. The sign of the result need not change monotonically with the number of steps. The lookup selects the closest tested payload by ratio and then the nearest work value in that row. It can also [match a one-Mac time](https://latentma.github.io/FluxwakeFabric/crossover.html?kib=16384&ms=22.6). This is a way to select a sample. A different kernel with the same runtime can behave differently.

## Run on your own pair

Start from a checkout of the repository on each Mac. Follow the [Thunderbolt setup](../../README.md#two-macs-over-thunderbolt-5). Use trusted, direct IPv4 peers with RDMA enabled on both Macs. These transfers have no authentication or encryption. The example opens eight consecutive TCP ports on the worker, starting at the supplied base port. The two paths stay connected throughout each payload size. There is no automatic fallback between them.

In `Examples/Crossover` on both machines run

```sh
swift build -c release -j 5
BIN="$(swift build -c release --show-bin-path)/Crossover"
```

Replace the documentation addresses with the addresses of your two Thunderbolt interfaces. Start the worker first, then launch the host within a minute.

```sh
# Worker, local IP first
"$BIN" worker 192.0.2.2 192.0.2.1 9800

# Host, local IP first
"$BIN" master 192.0.2.1 192.0.2.2 9800 > crossover.log
```

Require both processes to exit successfully and print `CROSS_DONE worker 160` and `CROSS_DONE master 160` respectively. Use the host log to make a separate report without changing the published measurements.

```sh
grep -Fx 'CROSS_DONE master 160' crossover.log
sed -nE 's/^CROSS_(HEADER|ROW) //p' crossover.log > local.csv
python3 ../../Benchmarks/plot_crossover.py --csv local.csv --output local.html
```

The checked-in report can be verified from the repository root with `python3 Benchmarks/plot_crossover.py --check`. It needs only Python 3.10+ and the CSV. Open the generated HTML directly, or use the hosted interactive version.

## What is timed and checked?

- The [kernel](Sources/Crossover/Oscillator.metal) integrates the same nonlinear oscillator as [ParameterSweep](../ParameterSweep/README.md), in FP32 with safe math and precise functions. RK4 uses a fixed time step of 1/1024. Each case reads a 16-byte parameter vector and writes a 16-byte result. The total trajectory count is twice the one-way payload divided by 16. Increasing the step count extends the simulated interval.
- Each row of the CSV records one triple on identical inputs. S means one GPU, T means TCP and R means direct RDMA. At each setting two warmup triples, indexed −2 and −1, precede all six permutations of S, T and R. Input values change between trials. Payload sizes and horizons run in ascending order.
- A host monotonic clock covers command encoding, dispatch, the scheduled transfers, worker execution, synchronization and host GPU completion. The peer already knows the schedule. Separate host GPU timestamps in the CSV are diagnostic only. The two results occupy distinct local and remote allocations. Concatenating them into one buffer would cost extra.
- Connection setup, direct registration, allocation, pipeline compilation, input generation and checks fall outside the timed intervals. Direct RDMA registers shared Metal memory. The source is immutable until both transports and all GPU readers finish. The worker sends its result only after GPU completion.
- All results, including warmups, are compared byte for byte with the single GPU. Each completed triple checks four times the one-way payload. The host also checks finiteness and eight CPU Double references per triple. Across this run the maximum absolute difference from those references was 2.524 × 10⁻⁶. These checks establish consistency on the measured hardware. They do not establish a convergence bound for other applications.
