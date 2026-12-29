import ClusterMemoryBus
import MetalCore
import Metal

func exchangeCounters(device: MTLDevice, master: Bool,
                      local: String, peer: String) throws {
    let bytes = MemoryLayout<UInt32>.size
    let page = try SharedPages(device: device, length: bytes)
    let rounds: UInt32 = 32
    let link = try ThunderboltChannel(
        master: master, reverse: false, host: peer, local: local,
        port: 9000, bytes: bytes, rounds: rounds,
        timeoutMS: 5_000, regions: [page])

    for tick in 0..<rounds {
        if master { page.address.storeBytes(of: tick, as: UInt32.self) }
        _ = try link.transfer(pool: 0, phase: tick, sending: master)
        if !master, page.address.load(as: UInt32.self) != tick {
            throw BusError("Unexpected counter")
        }
    }
}

let args = CommandLine.arguments
guard args.count == 4, ["master", "worker"].contains(args[1]),
      let device = MTLCreateSystemDefaultDevice() else {
    throw BusError("Usage on a Metal Mac: Counter master|worker LOCAL_IPV4 PEER_IPV4")
}
try exchangeCounters(device: device, master: args[1] == "master", local: args[2], peer: args[3])
print("32 counters transferred")
