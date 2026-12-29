# EXO、MLX、JACCL 和 Fluxwake Fabric 怎么选？

[English](compare.md) · [交互图解与流量计算器](https://latentma.github.io/FluxwakeFabric/compare.html#zh) · [回到首页](../README.zh-CN.md)

**看下一步计算需要谁的数据。** 三段独立素材可以各自转码。同一片声场里，波越过分区时，下一步需要邻居刚算出的值。这个依赖决定了多台 Mac 之间要传什么、多久传一次。

![三台 Mac 分别处理三份作业，或共同完成一次推理、一次数组求和、一次声场更新](assets/compare-workloads.zh-CN.svg)

| 你想完成的事 | 从这里开始 | 谁来决定如何拆分 |
| --- | --- | --- |
| 转码三段独立视频，或跑一批互不依赖的参数 | [任务队列](parallelism.zh-CN.md)，例如苹果文档中的 [Compressor 多机转码][compressor] | 提交独立作业，完成后收集文件或结果 |
| 多台设备一起回答一个模型请求 | [EXO][exo] | EXO 发现运行中的同伴，根据设备和连接拓扑安排模型分片，提供推理接口 |
| 对分布在不同机器上的数组求和、收集 | [MLX 分布式 API][mlx] | 你写数组程序，选择进程组与操作，通信后端实现数据交换 |
| 在自己的计算程序里做点对点或集合通信 | [独立 JACCL][jaccl] 或 [MPI 邻域通信][mpi] | 你组织进程和数据，通信库按给定操作交换 |
| 在本机运行 Metal 内核 | [Apple Metal][compute] | 你分配缓冲区、编码命令并同步 CPU 与 GPU |
| 已有 Swift + Metal 求解器，要明确指定哪些 GPU 数据可以传、何时可重用 | [Fabric 的 Swift 接口](../README.md#use-the-libraries-in-swift) | 应用划分网格与计算阶段。Fabric 管分块、接收确认、缓冲区复用和结果租约 |

## 苹果原生接口已经提供了什么？

![推理可用 EXO、MLX 和 JACCL。仿真示例用 MetalCore 和 ClusterMemoryBus。两者都可利用本机 Metal 与跨机雷电 RDMA](assets/compare-stacks.zh-CN.svg)

- **主机内**　[Metal 的 shared 模式][shared]让同一台 Mac 的 CPU 和 GPU 访问一块分配。另一台 Mac 要有自己的接收缓冲。两端不能解引用彼此的指针。
- **发现与建链**　[Bonjour 与 Network.framework][network]可用于发现服务和建立连接。EXO 也有自动发现和雷电 RDMA 支持。[Fabric 启动器](../Tools/README.md)寻找可信雷电 IPv4 链路上已启动并等待的工作机。实际 RDMA 传输需单独探测。
- **跨机通信**　[Apple TN3205][verbs]提供底层收发接口。[JACCL][wwdc]也能独立用于非 AI 程序。Fabric 直接调用系统 verbs，预挂等长接收，以 TCP 传递接收额度与排空确认。JACCL 在本仓库只用于[可选基准适配器](../Benchmarks/JACCL/README.md)。

图中表示一种可行的功能组合。EXO 和 MLX 可以采用其他后端。Fluid Lab 也能用 TCP。已有成熟的 MPI 或 JACCL 求解器，可以直接用现有通信层做边界交换。

## Fabric 把控制权留在哪里？

![中间节点每步分两次发出 576 KiB 的边界面，合计 1.125 MiB](assets/compare-faces.zh-CN.svg)

[Fluid Lab](fluid.md) 是线性声学示例。应用在三台 Mac 上沿深度等分网格。中间节点先向左发送压力面，再向右发送更新后的法向速度面。两端通过周期边界相邻。**求解器必须等到正确的边界，显示端可以沿用上一个完整快照。** 这两个时钟可以独立运行。

| 每步的计算口径 | 384 × 384 × 576，三台 Mac |
| --- | ---: |
| 每台负责的逻辑物理量，压力加三个 FP32 速度分量 | 384 × 384 × 192 × 16 B = 432 MiB |
| 每台新发出的边界数据，另有等量接收 | 2 × 384 × 384 × 4 B = 1.125 MiB |
| 三机直连，每次发送只计一次 | 6 个面 = 3.375 MiB |
| 两台工作机经主机中继，每个额外跳转再计一次 | 8 个面 = 4.500 MiB |

**0.26%** 是单节点发出的边界字节数与本地逻辑物理量之比。显存估算还需计入速度的 `float4` 布局、掩码和临时缓冲。链路另有每台工作机回传的 216 KiB 预览与 16 B 元数据、主机给每台工作机的 36 B 指令、协议开销和按需传输的快照。这里按[网格布局](../Sources/Fluid/Wave.swift)和[收发代码](../Sources/Fluid/Mesh.swift)计算字节量。可在[计算器](https://latentma.github.io/FluxwakeFabric/compare.html#zh)中切换网格与接线。

## 哪些比较有实测依据？

![两台 Mac Studio 各路径每组 100 次往返。JACCL 在 4 KiB 回显的延迟及 64 MiB 回显和仿射变换的有效吞吐均领先](assets/compare-evidence.zh-CN.svg)

**传输测试**　在两台 M5 Max Mac Studio 的同一条雷电 5 链路上，JACCL 在全部四组负载中的往返中位耗时最低。图中选了三组。64 MiB 回显有效吞吐为 JACCL 9.372、Fabric RDMA 8.372、Fabric TCP 7.924 GB/s，按双向有效字节除以累计往返时间计算。各路径的暂存方式与同步成本不同。见[全部数据与计时口径](../Benchmarks/README.md)。

**应用测试**　同一大网格，单机和三机直连分别达到 101.07 和 177.02 次更新/秒，三机为 **1.75×**。独立的 60 Hz 离屏光追测试中，单机 P99 为 **13.453 ms**，三机为 **15.939 ms**。这次单机的尾延迟更低。见[分别计时的两组实验](fluid-results.md)。

没有运行 EXO 推理对照。用模型做选型时，固定权重、量化、上下文和并发，比较首个 token 的等待时间、每秒生成量与内存。点对点 GB/s 无法回答这些问题。

[在 1–4 台 Mac 上运行](fluid.md) · [适用边界](limits.md) · [重建图示](../Benchmarks/plot_compare.py)

[exo]: https://github.com/exo-explore/exo#readme
[mlx]: https://ml-explore.github.io/mlx/build/html/usage/distributed.html
[jaccl]: https://github.com/ml-explore/mlx/blob/main/mlx/distributed/jaccl/lib/README.md
[wwdc]: https://developer.apple.com/videos/play/wwdc2026/233/
[compute]: https://developer.apple.com/documentation/metal/performing-calculations-on-a-gpu
[shared]: https://developer.apple.com/documentation/metal/mtlstoragemode/shared
[verbs]: https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt
[network]: https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api
[mpi]: https://docs.open-mpi.org/en/main/man-openmpi/man3/MPI_Neighbor_alltoallw.3.html
[compressor]: https://support.apple.com/en-us/101648
