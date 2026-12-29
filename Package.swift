// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FluxwakeFabric",
    platforms: [.macOS("26.2")],
    products: [
        .library(name: "ClusterMemoryBus", targets: ["ClusterMemoryBus"]),
        .library(name: "MetalCore", targets: ["MetalCore"]),
        .executable(name: "fabric-fluid", targets: ["Fluid"]),
        .executable(name: "fabric-bench", targets: ["FabricBench"]),
        .executable(name: "fabric-offload", targets: ["Offload"])
    ],
    targets: [
        .target(name: "CVerbsBridge", linkerSettings: [.linkedLibrary("rdma")]),
        .target(name: "ClusterMemoryBus", dependencies: ["CVerbsBridge"]),
        .target(name: "MetalCore", dependencies: ["ClusterMemoryBus"],
                resources: [.copy("Affine.metal"), .copy("Resident.metal")]),
        .executableTarget(name: "FabricBench", dependencies: ["ClusterMemoryBus", "MetalCore"]),
        .executableTarget(name: "Offload", dependencies: ["ClusterMemoryBus", "MetalCore"]),
        .executableTarget(name: "Fluid", dependencies: ["ClusterMemoryBus", "MetalCore"],
                          resources: [.copy("Wave.metal"), .copy("Optics.metal")]),
        .testTarget(name: "BusTests", dependencies: ["ClusterMemoryBus", "MetalCore", "Fluid"])
    ])
