import Foundation
import Metal
import ClusterMemoryBus
import MetalCore

private let sizes = [64 << 10, 1 << 20, 4 << 20, 16 << 20]
private let horizons: [UInt32] = [16, 128, 512, 2048, 8192]
// Each measured triple uses the same input for all three executions.
// The six permutations balance every path across first, middle and last.
private let orders = ["str", "rts", "str", "srt", "tsr", "trs", "rst", "rts"]
private let warmups = 2
private let rounds = horizons.count * orders.count
private func clockNS() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

private struct Endpoint {
    let master: Bool
    let local: String
    let peer: String
    let base: UInt16

    init() throws {
        let a = CommandLine.arguments
        guard a.count == 5, ["master", "worker"].contains(a[1]),
              !a[2].isEmpty, !a[3].isEmpty, a[2] != a[3],
              let port = UInt16(a[4]), (1025...65528).contains(port)
        else { throw BusError("Crossover master|worker LOCAL_IPV4 PEER_IPV4 BASE_PORT") }
        master = a[1] == "master"
        local = a[2]
        peer = a[3]
        base = port
    }
}

// The registered high half stays alive while the GPU reads the low half.
// The entire input is immutable until all three executions and checks finish.
private final class Shard: PageRegion {
    let owner: SharedPages
    let address: UnsafeMutableRawPointer
    let capacity: Int

    init(_ pages: SharedPages, offset: Int, bytes: Int) throws {
        guard offset >= 0, bytes > 0, bytes <= pages.capacity - offset else {
            throw BusError("Invalid shard")
        }
        owner = pages
        address = pages.address + offset
        capacity = bytes
    }
}

private struct Timing {
    let wallNS: UInt64
    let gpuNS: UInt64
}

private final class Run {
    let endpoint: Endpoint
    let solver: Solver
    let size: Int
    let records: Int
    let input: SharedPages
    let solo: SharedPages?
    let tcpOutput: SharedPages
    let rdmaOutput: SharedPages
    let tcpReply: SharedPages
    let rdmaReply: SharedPages
    let tcp: TCPChannel
    let rdma: ThunderboltChannel

    init(_ endpoint: Endpoint, _ solver: Solver, _ index: Int) throws {
        let n = sizes[index]
        let m = endpoint.master
        let d = solver.device
        let port = endpoint.base + UInt16(index * 2)
        let source = try SharedPages(device: d, length: m ? 2*n : n)
        let remoteInput = try Shard(source, offset: m ? n : 0, bytes: n)
        let t = try SharedPages(device: d, length: n)
        let r = try SharedPages(device: d, length: n)
        self.endpoint = endpoint
        self.solver = solver
        size = n
        records = n / MemoryLayout<SIMD4<Float>>.stride
        input = source
        solo = m ? try SharedPages(device: d, length: 2*n) : nil
        tcpReply = t
        rdmaReply = r
        tcpOutput = m ? try SharedPages(device: d, length: n) : t
        rdmaOutput = m ? try SharedPages(device: d, length: n) : r
        tcp = try TCPChannel(master: m, reverse: true, host: endpoint.peer, local: endpoint.local,
                             port: port, bytes: n, rounds: UInt32(rounds), timeoutMS: 60_000,
                             regions: [remoteInput, t])
        rdma = try ThunderboltChannel(master: m, reverse: true, host: endpoint.peer, local: endpoint.local,
                                      port: port + 1, bytes: n, rounds: UInt32(rounds), timeoutMS: 60_000,
                                      regions: [remoteInput, r])
    }

    // Each trial selects a different permutation from a 2^21 parameter grid.
    func fill(_ trial: Int) {
        let p = input.address.assumingMemoryBound(to: SIMD4<Float>.self)
        for i in 0..<(records * 2) {
            let j = (i * 104729 + trial * 97399) & ((1 << 21) - 1)
            p[i] = SIMD4(1 + Float(j % 64) / 16, 0.06 + Float(j / 64 % 32) / 64,
                         0.01 + Float(j / 2048 % 32) / 64, 0.3 + Float(j / 65536) * 0.03)
        }
    }

    func run(_ steps: UInt32, _ phase: UInt32, _ output: SharedPages,
             _ link: (any ShardChannel)?) throws -> Timing {
        let start = clockNS()
        if !endpoint.master {
            guard let link else { throw BusError("Worker needs a transport") }
            _ = try link.transfer(pool: 0, offset: 0, phase: phase, sending: false)
        }
        let command = try solver.submit(input, output, link == nil ? records * 2 : records, steps)
        if endpoint.master, let link {
            // The host GPU and network each own a separate result allocation.
            do {
                _ = try link.transfer(pool: 0, offset: 0, phase: phase, sending: true)
                _ = try link.transfer(pool: 1, offset: 0, phase: phase + 1, sending: false)
            } catch {
                command.waitUntilCompleted()
                throw error
            }
        }
        let gpu = try solver.finish(command)
        if !endpoint.master, let link {
            _ = try link.transfer(pool: 1, offset: 0, phase: phase + 1, sending: true)
        }
        return Timing(wallNS: clockNS() - start, gpuNS: gpu)
    }

    func check(_ full: SharedPages, steps: UInt32, trial: Int) throws -> Double {
        for (local, remote) in [(tcpOutput, tcpReply), (rdmaOutput, rdmaReply)] {
            guard memcmp(local.address, full.address, size) == 0,
                  memcmp(remote.address, full.address + size, size) == 0 else {
                throw BusError("Non-identical FP32 result at trial \(trial)")
            }
        }
        let values = full.address.assumingMemoryBound(to: SIMD4<Float>.self)
        for i in 0..<(2 * records) {
            let v = values[i]
            guard v.x.isFinite, v.y.isFinite, v.z.isFinite, v.w.isFinite else {
                throw BusError("Non-finite result at trial \(trial)")
            }
        }
        let params = input.address.assumingMemoryBound(to: SIMD4<Float>.self)
        var error = 0.0
        for base in [0, records] {
            for offset in [0, records / 2, records - 1, (trial * 1301 + 37) % records] {
                let i = base + offset
                error = max(error, try spot(params[i], steps, values[i]))
            }
        }
        return error
    }

    func triple(_ trial: Int) throws {
        let steps = horizons[trial / orders.count]
        let order = orders[trial % orders.count]
        let phase = (steps << 16) | UInt32(trial * 2)
        if endpoint.master { fill(trial) }
        var timings = [Character: Timing]()
        for path in order {
            switch path {
            case "s":
                if let solo { timings[path] = try run(steps, phase, solo, nil) }
            case "t": timings[path] = try run(steps, phase, tcpOutput, tcp)
            case "r": timings[path] = try run(steps, phase, rdmaOutput, rdma)
            default: throw BusError("Invalid execution order")
            }
        }
        if let solo {
            let error = try check(solo, steps: steps, trial: trial)
            guard let s = timings["s"], let t = timings["t"], let r = timings["r"] else {
                throw BusError("Incomplete triple")
            }
            let fields = [String(size), String(steps), String(trial % orders.count - warmups),
                          order, String(2 * records), String(s.wallNS), String(t.wallNS), String(r.wallNS),
                          String(s.gpuNS), String(t.gpuNS), String(r.gpuNS), String(4 * size), String(error)]
            print("CROSS_ROW " + fields.joined(separator: ","))
        }
    }
}

@main struct Crossover {
    static func main() throws {
        let endpoint = try Endpoint()
        let solver = try Solver()
        if endpoint.master {
            print("CROSS_HEADER bytes_each_way,steps,trial,order,cases,single_ns,tcp_ns,rdma_ns,single_gpu_ns,tcp_host_gpu_ns,rdma_host_gpu_ns,checked_bytes,max_abs_error")
        }
        for index in sizes.indices {
            try autoreleasepool {
                let group = try Run(endpoint, solver, index)
                for trial in 0..<rounds {
                    try autoreleasepool { try group.triple(trial) }
                }
            }
        }
        print("CROSS_DONE \(endpoint.master ? "master" : "worker") \(rounds * sizes.count)")
    }
}
