// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FabricCrossover",
    platforms: [.macOS("26.2")],
    dependencies: [.package(name: "FluxwakeFabric", path: "../..")],
    targets: [
        .executableTarget(name: "Crossover", dependencies: [
            .product(name: "ClusterMemoryBus", package: "FluxwakeFabric"),
            .product(name: "MetalCore", package: "FluxwakeFabric")
        ], resources: [.copy("Oscillator.metal")])
    ])
