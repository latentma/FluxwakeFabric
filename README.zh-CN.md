![Fluxwake Fabric，ClusterMemoryBus 与 MetalCore](docs/assets/fabric.jpg)

# Fluxwake Fabric

**一台 Mac 跑仿真太慢，怎么让手边的几台 Mac 一起算？**

Fluxwake Fabric 是我们开发 [Fluxwake 游戏引擎](docs/applications.md)时的副产物。当时我们想让另外两台 Mac 帮忙算流体和间接光照，同时让主机继续渲染，不用每画一帧都等它们。

后来，我们把跨机传输数据和调度 Metal 计算的代码抽出来，做成了独立的 Swift 包。拿 Fluid Lab 里的声波模拟来说，每台 Mac 只算自己那一块。相邻两台每步交换交界处的压力和速度，声波就能一路传过去。

<p align="center">
  <a href="https://github.com/exo-explore/exo#readme">EXO</a> 让多台 Mac 共同运行一个 AI 模型。<br>
  <strong>Fluxwake Fabric 让多台 Mac 共同模拟一个世界。</strong>
</p>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/one-world.zh-CN.png">
  <img src="docs/assets/one-world.zh-CN.gif" width="100%" alt="中间的 Mac 产生压力脉冲。三台 Mac 交换边界值，波峰跨过两条白线，在左右分区继续传播。">
</picture>

[动图原理与源码](Tools/illustrate_wave.py) · [在自己的 Mac 上运行 Fluid Lab](https://latentma.github.io/FluxwakeFabric/lab.html#zh) · [看三机实测回放](https://latentma.github.io/FluxwakeFabric/pulse.html#zh)

动图用 CPU 演示三个分区的协作。看中间的波峰越过两条白线，在左右两台 Mac 负责的区域继续传播。

在[三机直连的大网格示例](docs/compare.zh-CN.md)中，每台 Mac 负责 **432 MiB** 的物理量，每步发出的边界数据合计 **1.125 MiB**。预览和控制消息另计。[实测](docs/fluid-results.md)中，三机在大网格上的求解吞吐达到单机的 **1.75 倍**，小网格则是单机更快。

Fluxwake Fabric 是面向 Apple 芯片 Mac 的实验性 Swift 包。**ClusterMemoryBus** 负责 TCP、雷电 5 RDMA、分块和结果租约，**MetalCore** 负责本机共享缓冲区与 GPU 计算。各台 Mac 的内存相互独立，由应用决定传哪段数据、何时可以复用缓冲区。

[English](README.md) · [并行方式图解](docs/parallelism.zh-CN.md) · [MLS-MPM](docs/mpm.md) · [大缓冲传输](docs/large-transfers.md) · [基准与原始数据](Benchmarks/README.md) · [历史应用实测](docs/applications.md) · [示例](docs/workloads.md) · [MIT](LICENSE)

## [EXO、MLX、JACCL 和 Fluxwake Fabric 怎么选？](https://latentma.github.io/FluxwakeFabric/compare.html#zh)

[EXO](https://github.com/exo-explore/exo#readme) 可以把模型分到多台设备上。[MLX](https://ml-explore.github.io/mlx/build/html/usage/distributed.html) 提供分布式数组运算。**用 Fabric，Swift + Metal 应用自己决定交换哪段缓冲、GPU 何时可以复用。** 在 Fluid Lab 里，三台 Mac 共同推进同一片声场。

[![三台 Mac 分别完成作业，或共同完成模型推理、数组求和、声场更新](docs/assets/compare-workloads.zh-CN.svg)](docs/compare.zh-CN.md)

[四张图看懂差异](docs/compare.zh-CN.md) · [切换 1–4 台 Mac 与接线，计算每步流量](https://latentma.github.io/FluxwakeFabric/compare.html#zh) · [TCP、RDMA 与 JACCL 实测](Benchmarks/README.md)

## [Fluid Lab · 用 1 到 4 台 Mac 共同求解三维声场](https://latentma.github.io/FluxwakeFabric/lab.html#zh)

[![查看三机声场的六帧 Metal 体积光追输出](docs/assets/lab-3.jpg)](https://latentma.github.io/FluxwakeFabric/lab.html#zh)

**当前 main 分支提供完整示例。** 每台机器运行 `bash Tools/install.sh`，再执行 `export PATH="$HOME/.local/bin:$PATH"`。可信直连的工作机分别运行 `fluxwake-fabric worker`，主机运行 `fluxwake-fabric discover` 和 `fluxwake-fabric demo fluid`。程序自动检查雷电 IPv4 端口和两端 RDMA 能力。点击注入压力波，拖动刚性球，空格暂停。单机体验加 `--nodes 1`。使用 `probe` 可以真正双向收发校验，每次探测或运行后需要重新启动工作机。

**8,493 万格**不限制求解频率时，单机每秒更新 **101.07** 次，三机 RDMA 为 **177.02** 次。小网格单机更快。相同大网格改为每秒推进 60 步、逐步执行 1080p 离屏体积光追后，单机 P99 为 **13.45 ms**，三机为 **15.94 ms**。实机最多测到三台，四节点已通过 TCP 多进程回环。

[安装与复现](docs/fluid.md) · [自动发现与中继](Tools/README.md) · [15 组实测](docs/fluid-results.md) · [真实接线图](https://latentma.github.io/FluxwakeFabric/cables.html) · [TCP、RDMA、单机分界图](https://latentma.github.io/FluxwakeFabric/crossover.html?lang=zh) · [10 分钟离屏光追与截止时间实测](https://latentma.github.io/FluxwakeFabric/soak.html)

## [Pulse · 三台 Mac 实时求解，主机做体积光追](https://latentma.github.io/FluxwakeFabric/pulse.html#zh)

同样的 **1,062 万网格**，单机带光追 **44.32 FPS**，三机带光追 **60.00 FPS**，实际帧间隔 P99 从 33.33 ms 到 16.67 ms。主机和两台 Worker 每步交换两轮边界，主机根据同一时刻的三维压力样本追踪体积光、阴影和地面反射。

[![点击观看 600 步回放，切换三维视角](docs/assets/pulse.png)](https://latentma.github.io/FluxwakeFabric/pulse.html#zh)

[看实测视频并旋转流场](https://latentma.github.io/FluxwakeFabric/pulse.html#zh) · [逐帧数据](docs/data/live-timed.csv) · [方法与局限](docs/limits.md) · [运行独立参数扫描](Examples/ParameterSweep/README.md)

10 秒内显示了 600 个不同的求解步，实际推进 **2.289 毫秒物理时间**。三机从求解开始到显示的中位延迟为 **43.65 ms**。网页用记录的数据回放。引擎和原生 CFD 求解器独立于开源库。

2.01 亿网格的独立大算例，三机推进 **3.13×**，含分发和回收 **2.48×**。每次传输相同 16 MiB 的参数扫描随计算量从 **0.24× 到 2.15×**。游戏中的光照探针卸载没有显著提升整体帧率。

**三台 Mac 共同求解一个流场。** [历史 CFD 测试](docs/applications.md)中，8 种网格有 4 种的求解加速超过 **2 倍**。128 × 128 × 1,152 网格含 Halo 通信达到 **2.23×**，把首次分发和最终回收也算进去为 **1.91×**。最小网格含首尾只有 **0.49×**。

## 值得把任务交给另一台 Mac 吗？

| 任务 | 使用建议 |
| --- | --- |
| 离线烘焙、独立矩阵分片、参数扫描 | 每个分片多算几步再回传，允许无副作用的任务重试。仓库提供矩阵示例。 |
| 大型 CFD 网格 | 常驻子域，交叠计算内部与相邻边界交换。所有边界更新必须等到正确代次的邻居数据。 |
| 光照探针等异步视觉结果 | 显示线程只领取已完成结果，处理过期和掉线。晚几帧可用的任务更合适。 |
| 输入响应、碰撞判定、相机、每帧必须完成的小任务 | 优先留在本机。64 MiB 一次空回传就超过 120 Hz 的 8.33 ms 帧预算。 |
| 希望几个 Mac 直接共用一个 GPU 地址空间，或要开箱即用的大模型推理 | 每个节点仍需独立分配。这里提供消息传输、缓冲管理和算例，推理系统另选。 |

### 历史引擎案例

三台 M5 Max 的周期 FP32 欧拉流场试验，按配对倍率取中位数。192³ 网格每步从 11.521 ms 到 5.877 ms，**推进 1.96×，含初次分发与末次回收 1.70×**。128 × 128 × 1,152 网格对应 2.23× 和 1.91×。小到 64 × 64 × 96 时，含首尾仅 0.49×。计时排除编译、建链和事后 CPU 审计。[36 组配对](docs/data/cfd-paired.csv)与[守恒量](docs/data/cfd-conservation.csv)可独立核算。

主机同时渲染时，单机基线也开着相同渲染。下表是 192³ 额外 CFD 的实机对照，按主机和两台 Worker 的 Z 层数分区，速度倍率均指 CFD。

| 同时渲染 | 分区 | 求解加速 | 加上分发回收 | 呈现 FPS | 帧间隔 P99 |
| --- | --- | ---: | ---: | ---: | ---: |
| 默认可变光栅化率 | 48 / 72 / 72 | **2.380×** | **2.309×** | 96.91 | 50.00 ms |
| 默认可变光栅化率 | 16 / 88 / 88 | 1.962× | 1.904× | **119.37** | **8.33 ms** |
| 原生路径追踪 | 48 / 72 / 72 | **2.455×** | **2.388×** | 18.11 | 66.67 ms |
| 原生路径追踪 | 8 / 92 / 92 | 2.347× | 2.276× | 30.27 | 41.67 ms |

这四行各含 1,440 步，呈现指标只取固定机位的分布式求解窗口。另一组 120 秒混合射击回放交替运行单机和三机对照，其中 16 / 88 / 88 的求解达到 **2.428×**，该分区求解窗口呈现 77.27 FPS、P99 58.33 ms。这个数字不代表连续 120 秒独占该分区的帧率。[全部 19 组分区数据](docs/data/cfd-render.csv)。

![三机与主机渲染并发时的求解加速、呈现 FPS 和 P99](docs/assets/cfd-render.svg)

另一次游戏光栅测试在固定机位做四个 120 秒窗口。双机分别刷新近场和远场间接光探针。关闭与开启分别为 117.06 和 117.10 FPS，呈现间隔 P99 均为 16.67 ms。超过 20.83 ms 的间隔从 75 次增加到 131 次。180 次亮灯时，两层新数据首次同帧呈现的延迟 P50 为 32.77 ms，P99 为 57.74 ms。**没有证据说明提升了帧率，也不能据此保证持续射击体验。** [渲染统计](docs/data/probes.json)和[同时运行光追与 CFD 的反例](docs/applications.md)说明了争用风险。

这些是提取开源库之前的应用研究。仓库不含游戏、场景资产、CFD 求解器或私人调度器。下方每种传输的对照可以从公开代码重新运行。

## 一次算两份，和两台一起算一份，差别在哪？

![独立任务各解一例，空间分区交换邻域，流水线让不同批次的阶段重叠。](docs/assets/parallel-patterns.svg)

任务并行把两个算例分别派出去。数据并行让多个节点共同更新同一批数据的不同部分。流水线让 GPU 计算下一帧时，网络队列发送上一帧。它们可以组合使用。判断收益时，分别测批量吞吐、单次求解时间和输出间隔。

[看中文图解和真实时间线](docs/parallelism.zh-CN.md) · [在主页切换实测图表](https://latentma.github.io/FluxwakeFabric/#experiments)

### 两台 Mac 跑 MLS-MPM，快了多少？

两份独立任务分给两台 Mac，批量吞吐是单机依次运行的 **1.91–1.97 倍**。另一个实验让一台 Worker 独立求解，把每帧完整的位置和质量发回。保持每次 336 个子步、24 份快照和同样的 GPU 拷贝后，流水线让整次任务用时减少了 **4.4%–5.6%**。这里没有把一份 MLS-MPM 网格拆给两台 GPU。

![真实测量的 GPU 与网络时间线。发送时间重叠比例和整次任务节省比例使用不同分母。](docs/assets/mpm-pipeline.svg)

[查看全部 198 次求解、1,818 份粒子快照与测量边界](docs/mpm.md)。求解器由外部应用提供，开源包可复算统计和图表。

### 单条消息不到 16 MiB，为什么能传 6 GiB？

[Apple TN3205](https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt) 给出的单条消息上限为 16,773,120 字节。Fabric 每块发 4 MiB，末块按真实长度发。**单程 6 GiB 加 1 字节**拆成 1,537 块、33 个逻辑窗口，三轮全量校验通过，往返中位数约 1.80 秒。

![四档大缓冲传输实测、分块数、窗口数与有效吞吐](docs/assets/large-transfers.svg)

每端固定注册两块 12 MiB 数据缓冲。大数组仍占本机内存，6 GiB 这档主端的三块矩阵合计略超 18 GiB，另一端两块略超 12 GiB。[查看实测和复现命令](docs/large-transfers.md)。6 GiB 是这组实验测到的最大输入。

## 一台 Mac 先跑通

需要 Apple 芯片 Mac、macOS 26.2 以上、Swift 6、包含 `librdma.tbd` 和 `infiniband/verbs.h` 的 SDK。命令行示例需要可用的 Metal 设备。TCP 回环不要求开通 RDMA。

```sh
git clone https://github.com/latentma/FluxwakeFabric.git
cd FluxwakeFabric
swift build -c release
swift test -c release
```

两个终端都进入仓库目录，先启动 A，30 秒内启动 B。

```sh
# A
"$(swift build -c release --show-bin-path)/fabric-bench" --role master --transport tcp --workload affine
# B
"$(swift build -c release --show-bin-path)/fabric-bench" --role worker --transport tcp --workload affine
```

主端的 `CMB_RESULT` 应包含 55 次校验和 50 个计时样本。前五次预热也校验。用 `.package(url: "https://github.com/latentma/FluxwakeFabric.git", exact: "0.1.1")` 固定到[已发布的 Swift 6.3 兼容修复版](https://github.com/latentma/FluxwakeFabric/releases/tag/0.1.1)。参见[独立消费方](Examples/Consumer/Package.swift)和[版本说明](CHANGELOG.md)。

## 两台 Mac 用雷电直连

两端先照 [Apple TN3205](https://developer.apple.com/documentation/technotes/tn3205-low-latency-communication-with-rdma-over-thunderbolt) 检查机型、系统设置与端口，编译同一份源码。将 `LOCAL_IP` 和 `PEER_IP` 分别设为本端与对端的直连接口 IPv4。第二台交换地址，先启动主端。

```sh
# A
"$(swift build -c release --show-bin-path)/fabric-offload" --role master \
  --bind "$LOCAL_IP" --host "$PEER_IP" --port 9000 --bytes 67108864 --mode direct
# B
"$(swift build -c release --show-bin-path)/fabric-offload" --role worker \
  --bind "$LOCAL_IP" --host "$PEER_IP" --port 9000 --bytes 67108864 --mode direct
```

双方看到 `PASS`，主端 `mismatches=0` 即通过。两端改为 `--bytes 402653196 --mode slab` 可以验证跨窗口。直接注册让 RDMA 和本地 GPU 使用同一分配。双 Slab 固定注册两块 12 MiB 的数据缓冲，跨窗口需要额外的 GPU 搬运。两种路径均使用 UC 双边收发，控制面通过 TCP 协商。

## 同一条雷电链路的实测

两台 M5 Max Mac Studio，macOS 27.3.1，单条雷电 5。每格 100 次往返，数值为发送与返回的有效字节总和除以 RTT 总和，单位 GB/s。数据生成与全量逐位校验放在计时外。

| 每次往返负载 | TCP | 直接注册 RDMA | JACCL |
| --- | ---: | ---: | ---: |
| 4 KiB · 原样往返 | 0.018 | 0.024 | 0.251 |
| 1 MiB · 原样往返 | 1.688 | 3.255 | 7.399 |
| 64 MiB · 原样往返 | 7.924 | 8.372 | 9.372 |
| 64 MiB · Metal FP32 | 7.097 | 7.398 | 8.219 |

JACCL 在四组点对点测试中都最快。它是可选的上游基准适配器。直接注册路径的优势是应用能控制缓冲所有权、GPU 读写时机和注册内存上限。两种 RDMA 实现的协议和内存搬运不同。该表不能推导模型推理速度、多卡集合通信或游戏帧率。

[基准方法和复现](Benchmarks/README.md) · [安全边界](SECURITY.md) · [参与贡献](CONTRIBUTING.md)

仅限可信直连网络。传输没有内置加密和身份认证。失败时丢弃半成品，重新建立会话并恢复应用状态。macOS 26.2 是部署目标，实机测试使用 27.3.1。
