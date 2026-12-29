![Fluxwake Fabric，ClusterMemoryBus 与 MetalCore](docs/assets/fabric.jpg)

# Fluxwake Fabric · 用 Swift 和 Metal 做跨 Mac 计算

把一台 Mac 的数据传到另一台 Mac 的共享 Metal 缓冲区，由对端 GPU 计算，再取回需要的结果。**ClusterMemoryBus** 负责 TCP、雷电 5 RDMA、分块和结果租约，**MetalCore** 负责本机统一内存、GPU 搬运和异步计算。每台 Mac 独立持有自己的物理内存，跨机传输需要显式收发。

[English](README.md) · [基准与原始数据](Benchmarks/README.md) · [历史应用实测](docs/applications.md) · [示例](docs/workloads.md) · [MIT](LICENSE)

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

另一次游戏光栅测试在固定机位做四个 120 秒窗口。双机分别刷新近场和远场间接光探针。关闭与开启分别为 117.06 和 117.10 FPS，呈现间隔 P99 均为 16.67 ms。超过 20.83 ms 的间隔从 75 次增加到 131 次。180 次亮灯时，两层新数据首次同帧呈现的延迟 P50 为 32.77 ms，P99 为 57.74 ms。**没有证据说明提升了帧率，也不能据此保证持续射击体验。** [渲染统计](docs/data/probes.json)和[同时运行光追与 CFD 的反例](docs/applications.md)说明了争用风险。

这些是提取开源库之前的应用研究。仓库不含游戏、场景资产、CFD 求解器或私人调度器。下方每种传输的对照可以从公开代码重新运行。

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

主端的 `CMB_RESULT` 应包含 55 次校验和 50 个计时样本。前五次预热也校验。SwiftPM 依赖可固定为 `.package(url: "https://github.com/latentma/FluxwakeFabric.git", exact: "0.1.0")`。产品配置见[独立消费方](Examples/Consumer/Package.swift)和[版本说明](CHANGELOG.md)。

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
