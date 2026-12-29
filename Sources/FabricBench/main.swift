import ClusterMemoryBus
import Darwin
import Foundation
import Metal
import MetalCore
import Synchronization

struct Options {
    let master, reverse, affine: Bool
    let local, host, transport: String
    let library: String?
    let bytes, rounds, warmup, timeout: Int
    let port: UInt16
    static let usage = """
    fabric-bench --role master|worker --transport tcp|rdma|jaccl
        [--bind LOCAL_IPV4 --host PEER_IPV4] [--port 9000] [--reverse]
        [--workload echo|affine] [--bytes 1048576] [--warmup 5] [--rounds 50]
        [--timeout-ms 30000] [--jaccl-lib .build/jaccl/libFabricJACCL.dylib]
    Use identical options on both ends except role, bind, host and local library path.
    TCP defaults to loopback. RDMA and JACCL require both direct-link addresses.
    """
    init() throws {
        var args = CommandLine.arguments.dropFirst().makeIterator()
        var fields = [String: String]()
        while let key = args.next() {
            guard fields[key] == nil else { throw BusError("Duplicate flag \(key)") }
            if key == "--reverse" { fields[key] = "yes"; continue }
            guard ["--role","--transport","--bind","--host","--port","--bytes","--warmup","--rounds",
                   "--timeout-ms","--workload","--jaccl-lib"].contains(key),
                  let value = args.next(), !value.hasPrefix("--") else { throw BusError(Self.usage) }
            fields[key] = value
        }
        guard let role = fields["--role"], ["master", "worker"].contains(role),
              let wire = fields["--transport"], ["tcp", "rdma", "jaccl"].contains(wire),
              let p = UInt16(fields["--port"] ?? "9000"), p > 1023,
              let n = Int(fields["--bytes"] ?? "1048576"), (4...192*1048576).contains(n), n % 4 == 0,
              let r = Int(fields["--rounds"] ?? "50"), (1...100000).contains(r),
              let w = Int(fields["--warmup"] ?? "5"), (0...10000).contains(w),
              let t = Int(fields["--timeout-ms"] ?? "30000"), (100...180000).contains(t),
              ["affine","echo"].contains(fields["--workload"] ?? "echo"),
              (wire == "jaccl") == (fields["--jaccl-lib"] != nil)
        else { throw BusError(Self.usage) }
        transport = wire
        master = role == "master"
        reverse = fields["--reverse"] != nil
        affine = fields["--workload"] == "affine"
        bytes = n
        rounds = r
        warmup = w
        timeout = t
        port = p
        library = fields["--jaccl-lib"]
        let a = fields["--bind"] ?? "127.0.0.1", b = fields["--host"] ?? "127.0.0.1"
        var ip = in_addr()
        let endpoints: [String] = [a, b]
        guard endpoints.allSatisfy({ address in
            address.withCString { inet_pton(AF_INET, $0, &ip) == 1 && ip.s_addr != 0 }
        }),
              wire == "tcp" || (a != b && fields["--host"] != nil && fields["--bind"] != nil)
        else { throw BusError(Self.usage) }
        local = a
        host = b
    }
}

private func run() throws {
    let c = try Options()
    guard let device = MTLCreateSystemDefaultDevice() else { throw BusError("No Metal device") }
    let input = try SharedPages(device: device, length: c.bytes)
    let output = try SharedPages(device: device, length: c.bytes)
    let regions = [input, output]
    let compute = c.affine && !c.master ? try Affine(device: device) : nil
    let words = c.bytes / 4
    let src = input.address.bindMemory(to: Float.self, capacity: words)
    let dst = output.address.bindMemory(to: Float.self, capacity: words)
    let channel: any ShardChannel
    // A benchmark-specific session identifier in the equal-size handshake.
    // Encode all workload parameters so mismatched endpoints fail before timing.
    let shape = UInt32(c.rounds) | UInt32(c.warmup) << 17 | (c.affine ? 1 << 31 : 0)
    func armWatchdog() { _ = alarm(UInt32((c.timeout + 999) / 1000 + 5)) }
    armWatchdog()
    defer { _ = alarm(0) }
    switch c.transport {
    case "tcp":
        channel = try TCPChannel(master: c.master, reverse: c.reverse, host: c.host, local: c.local,
                                 port: c.port, bytes: c.bytes, rounds: shape,
                                 timeoutMS: UInt32(c.timeout), regions: regions)
    case "rdma":
        channel = try ThunderboltChannel(master: c.master, reverse: c.reverse, host: c.host, local: c.local,
                                         port: c.port, bytes: c.bytes, rounds: shape,
                                         timeoutMS: UInt32(c.timeout), regions: regions)
    case "jaccl":
        channel = try JACCL(c, regions)
    default: throw BusError("Unknown transport")
    }
    var times = [UInt64]()
    var gpuUS = [Double]()
    for i in 0..<(c.rounds + c.warmup) {
        armWatchdog()
        let phase = UInt32(i * 2)
        if c.master {
            // Every 64 MiB spans a permutation of all signed 24-bit integers.
            // A whole 4 MiB chunk swap is observable. Both x and 2*x+1 are exact.
            for j in 0..<words { src[j] = Float(((j &* 17 &+ i) & 0xff_ffff) - 0x80_0000) }
            let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            _ = try channel.transfer(pool: 0, offset: 0, phase: phase, sending: true)
            _ = try channel.transfer(pool: 1, offset: 0, phase: phase + 1, sending: false)
            let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
            for j in 0..<words {
                let x = Float(((j &* 17 &+ i) & 0xff_ffff) - 0x80_0000)
                let expected = c.affine ? 2 * x + 1 : x
                if dst[j].bitPattern != expected.bitPattern {
                    throw BusError("Data mismatch at round \(i), Float \(j)")
                }
            }
            if i >= c.warmup { times.append(elapsed) }
        } else {
            _ = try channel.transfer(pool: 0, offset: 0, phase: phase, sending: false)
            if let compute {
                let done = DispatchSemaphore(value: 0)
                let result = Mutex<Result<Double, ComputeError>?>(nil)
                try compute.submit(input.buffer, output.buffer, offset: 0, bytes: c.bytes) { value in
                    result.withLock { $0 = value }
                    done.signal()
                }
                guard done.wait(timeout: .now() + .milliseconds(c.timeout)) == .success,
                      let value = result.withLock({ $0 }) else { throw BusError("GPU timeout") }
                let us = try value.get()
                guard us.isFinite && us > 0 else { throw BusError("Missing GPU counter") }
                if i >= c.warmup { gpuUS.append(us) }
            }
            _ = try channel.transfer(pool: c.affine ? 1 : 0, offset: 0, phase: phase + 1, sending: true)
        }
    }
    var record: [String: Any] = [
        "schema": 1, "transport": c.transport, "workload": c.affine ? "affine" : "echo",
        "role": c.master ? "master" : "worker", "device": device.name,
        "bytes": c.bytes, "rounds": c.rounds, "warmup": c.warmup
    ]
    if c.transport == "jaccl" { record["jaccl_revision"] = JACCL.revision }
    if c.master {
        record["validated_rounds"] = c.rounds + c.warmup
        record["rtt_ns"] = times
        record["payload_GBps"] = Double(2 * c.bytes * c.rounds) / Double(times.reduce(0, +))
    } else if c.affine {
        record["worker_gpu_us"] = gpuUS
    }
    let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    print("CMB_RESULT " + String(decoding: data, as: UTF8.self))
}

if CommandLine.arguments.dropFirst().elementsEqual(["--help"]) { print(Options.usage); exit(0) }
do { try run() }
catch {
    FileHandle.standardError.write(Data("fabric-bench: \(error)\n".utf8))
    exit(1)
}
