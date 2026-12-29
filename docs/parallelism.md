# How to split GPU work between Macs

**Distributed computing describes where work runs. Task, data and pipeline parallelism describe how the work is divided.** One application can use all three. The most useful design question is which result another Mac must receive before it can proceed.

[中文说明](parallelism.zh-CN.md) · [Try the package](../README.md) · [Protocol and ownership](architecture.md) · [Measurements](../Benchmarks/README.md)

![Independent jobs finish separate cases, spatial partitions exchange halos, and pipeline stages overlap across batches.](assets/parallel-patterns.svg)

## Three different experiments

| Divide by | What a Mac owns | When it waits | Measure |
| --- | --- | --- | --- |
| **Task** | A complete case with its own state | At dispatch and completion, possibly a final join | Jobs per hour and time to finish the entire batch |
| **Data** | A portion of one problem | Whenever the next operation needs a neighbor or a reduction | Time to finish the same problem, error at interfaces and conservation |
| **Stage** | An operation on successive outputs | When its input is missing or its output buffers are still leased | Time to first output, steady output interval and full elapsed time |

**Task parallelism.** Two independent material simulations can be initialized on different Macs. Only a command and a completion record have to cross the link if the output stays on the worker. An ordinary job queue is a good fit here. Most of the gain comes from having another GPU. A result from that test says little about RDMA performance. See the [two-job MLS-MPM measurements](mpm.md). The package's [shard queue](../Sources/ClusterMemoryBus/ShardQueue.swift) demonstrates independent assignment and retry.

**Data parallelism.** Apply the same update to different data. A block of independent pixels may need no neighbor traffic. A fluid grid usually does. In our [three-Mac CFD study](applications.md), each Mac held a different part of the same grid and exchanged two layers of cells per face for each solver stage. This is spatial domain decomposition. In ML, [distributed data parallel training](https://docs.pytorch.org/docs/stable/generated/torch.nn.parallel.DistributedDataParallel.html) typically replicates a model and synchronizes gradients across different input batches. These are distinct communication patterns. We measured neither model training nor all-reduce.

**Pipeline parallelism.** A producer can compute output 2 while another stage transmits output 1, as long as the producer cannot overwrite bytes still in use. Backpressure starts when both output slots are busy. The [measured snapshot pipeline](mpm.md) overlaps a solver and a communication queue. A [model pipeline](https://docs.pytorch.org/docs/stable/distributed.pipelining.html) instead assigns successive model stages to different devices. Fluxwake Fabric provides low-level building blocks. It does not partition models automatically.

## Combine the three

Imagine a parameter sweep with several independent runs. Schedule **runs as tasks**. For the largest run, **split its grid by space**. Overlap independent interior work with halo exchange. **Pipeline completed outputs** to a consumer while the simulation prepares the next output. The diagram illustrates this design. It is separate from the measured time trace below.

![Two workers exchange halos while computing interiors. Edges wait for the matching neighbor. The host keeps the last complete output until the next set arrives.](assets/pipeline.svg)

1. Give every physical step, stage and subdomain a stable identity. Send each boundary from a completed allocation. Receive into a separate allocation.
2. Run interior work that depends only on local data. Advance a boundary only after all required halos for that stage have arrived. On failure, abort or restore the coupled solve from a consistent checkpoint.
3. Give an optional viewer the last complete snapshot via [LatestRing](../Sources/ClusterMemoryBus/LatestRing.swift). A viewer can skip obsolete outputs. The solver needs all mandatory inputs. A lease lasts until its last GPU reader has completed.
4. Use one serial I/O owner per channel. Measure the time seen by the consumer, including the final drain. The [slab protocol](large-transfers.md) can stream a large buffer in chunks but does not remove this dependency.

## Check the claim against a real trace

![Measured start of the next GPU frame during transmission of a particle snapshot](assets/mpm-pipeline.svg)

The two modes sent the same 24 position-and-mass snapshots per run. Both copied each output once into a registered Metal buffer. The shaded bars show one measured window. The percentages summarize six trials per mode. A large fraction of the transfer can overlap even when the entire job gets only a few percent faster. See [the raw intervals and measurement boundaries](mpm.md).

## Pick the first test

- **Independent work** such as a parameter sweep or offline bake can start with a job queue. Adopt a persistent channel when dispatch or returning buffers becomes a measurable bottleneck.
- **A large coupled grid** can benefit when interior computation hides boundary exchange. The smaller CFD cases in [our scaling curve](assets/cfd-scaling.svg) lost time. Test the actual shape and step count.
- **A live visualization** with tolerable delay can consume snapshots. Measure the time from an input change to a presented image. [The probe experiment](applications.md#asynchronous-dynamic-diffuse-global-illumination) illustrates why average FPS alone misses long gaps.
- **A same-frame dependency** such as player contact or a camera transform should start on the host. Even a fast link adds synchronization and a failure mode.
