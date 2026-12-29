import ClusterMemoryBus
import Darwin
import Foundation
import Metal
import MetalCore
import Synchronization

func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
func ms(_ start: UInt64) -> Double { Double(now() - start) / 1e6 }

// Only the network owner writes the buffers. Consumer retains the pool and
// reads just one scalar while it holds the matching atomic ring lease.
final class Session: @unchecked Sendable {
    let pool: SharedPool
    let ring = LatestRing(doubleBuffered: true)
    private final class Stamp { let value = Atomic<UInt64>(0) }
    private let stamps = [Stamp(),Stamp()]
    let status = Atomic<Int>(0)
    let c: Config
    let device: MTLDevice

    init(_ config: Config) throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw BusError("No Metal device") }
        c = config
        device = gpu
        pool = try SharedPool(device: gpu, length: c.bytes, doubleBuffered: c.master)
        print(gpu.name, "role=\(c.master ? "master" : "worker") bytes=\(c.bytes)",
              "page=\(getpagesize()) sharedCapacity=\(pool.input.capacity) chunk=\(ThunderboltChannel.chunk)",
              "chunks=\((c.bytes-1)/ThunderboltChannel.chunk+1) tail=\((c.bytes-1)%ThunderboltChannel.chunk+1)")
    }

    // Distinct local canaries detect both an oversized transfer and kernel writes.
    private func checkPadding(_ page: SharedPages, _ byte: UInt8) throws {
        for j in c.bytes..<page.capacity {
            if page.address.load(fromByteOffset: j, as: UInt8.self) != byte {
                throw BusError("Padding overwritten at byte \(j)")
            }
        }
    }

    func run() throws {
        let inputPad: UInt8 = c.master ? 0x37 : 0x51
        let outputPad: UInt8 = c.master ? 0x62 : 0xc3
        for page in [pool.input] + pool.outputs {
            memset(page.address.advanced(by: c.bytes), Int32(page === pool.input ? inputPad : outputPad),
                   page.capacity - c.bytes)
        }
        let compute = c.master ? nil : try Affine(device: device)
        let staging = c.slab ? try SlabPool(device: device, slots: 2,
            capacity: 3*ThunderboltChannel.chunk, timeoutMS: c.timeout) : nil
        let bus = try ThunderboltChannel(master: c.master, reverse: c.reverse, host: c.host,
            local: c.local, port: c.port, bytes: c.bytes, rounds: UInt32(c.rounds),
            timeoutMS: UInt32(c.timeout), regions: [pool.input] + pool.outputs, staging: staging)
        let src = pool.input.address.bindMemory(to: Float.self, capacity: c.bytes/4)
        let dst = pool.outputs.map { $0.address.bindMemory(to: Float.self, capacity: c.bytes/4) }
        var rtts = [Double]()
        for i in 0..<c.rounds {
            let phase = UInt32(i*2)
            var gpuUS = 0.0, backMS = 0.0, dispatchMS = 0.0
            if let compute {
                _ = try bus.transfer(pool: 0, phase: phase, sending: false)
                guard c.bytes < 4 || src[0] == Float(i) else { throw BusError("Stale input: \(i)") }
                if i == min(1,c.rounds-1), c.stall > 0 { usleep(useconds_t(c.stall*1000)) }
                let done = DispatchSemaphore(value: 0)
                let result = Mutex<Result<Double,ComputeError>>(.failure(.execution))
                let begin = now()
                try compute.submit(pool.input.buffer, pool.outputs[0].buffer, offset: 0, bytes: c.bytes) { value in
                    result.withLock { $0 = value }
                    done.signal()
                }
                guard done.wait(timeout: .now() + .milliseconds(c.timeout)) == .success
                    else { throw BusError("GPU timeout") }
                dispatchMS = ms(begin)
                gpuUS = try result.withLock { try $0.get() }
                backMS = try bus.transfer(pool: 1, phase: phase+1, sending: true)
                try checkPadding(pool.input, inputPad)
                try checkPadding(pool.outputs[0], outputPad)
                print(String(format: "worker round=%d gpu_ms=%.4f dispatch_ms=%.4f return_ms=%.4f",
                             i, gpuUS/1000, dispatchMS, backMS))
                try bus.exchangeTimings(gpuUS: &gpuUS, returnMS: &backMS, dispatchMS: &dispatchMS)
            } else {
                let seq = UInt64(i)
                // Fixed-length session: only the producer may defer the next round.
                let deadline = now() + UInt64(min(500,c.timeout/2))*1_000_000
                var lease = ring.tryReserve(seq)
                while lease == nil && now() < deadline {
                    usleep(100)
                    lease = ring.tryReserve(seq)
                }
                guard let ticket = lease else { throw BusError("Result lease timeout") }
                stamps[ticket.slot].value.store(now(), ordering: .relaxed)
                // Distinct across chunks AND rounds. Integer-valued FP32 is exact here.
                for j in 0..<(c.bytes/4) {
                    src[j] = Float(((j &* 31) ^ (j >> 13) ^ (i &* 7919)) & 0x3fffff)
                }
                if c.bytes >= 4 { src[0] = Float(i) }
                for j in (c.bytes/4*4)..<c.bytes {
                    pool.input.address.storeBytes(of: UInt8(truncatingIfNeeded: i+j), toByteOffset: j, as: UInt8.self)
                }
                let begin = now()
                let upMS = try bus.transfer(pool: 0, phase: phase, sending: true)
                _ = try bus.transfer(pool: 1+ticket.slot, phase: phase+1, sending: false)
                let rtt = ms(begin)
                let validation = now(), out = dst[ticket.slot]
                for j in 0..<(c.bytes/4) {
                    let expected = 2*src[j]+1
                    guard out[j].bitPattern == expected.bitPattern else {
                        throw BusError("Mismatch round=\(i) index=\(j) got=\(out[j]) expected=\(expected)")
                    }
                }
                for j in (c.bytes/4*4)..<c.bytes {
                    let actual = pool.outputs[ticket.slot].address.load(fromByteOffset: j, as: UInt8.self)
                    guard actual == UInt8(truncatingIfNeeded: i+j) ^ 0xa5 else {
                        throw BusError("Byte tail mismatch at offset \(j)")
                    }
                }
                try checkPadding(pool.input, inputPad)
                try checkPadding(pool.outputs[ticket.slot], outputPad)
                let verifyMS = ms(validation)
                try bus.exchangeTimings(gpuUS: &gpuUS, returnMS: &backMS, dispatchMS: &dispatchMS)
                guard ring.publish(ticket) else { throw BusError("Ticket expired") }
                let mb = Double(c.bytes)/1e6
                rtts.append(rtt)
                print(String(format: "round=%d up_ms=%.4f gpu_ms=%.4f dispatch_ms=%.4f return_ms=%.4f RTT_ms=%.4f up_GBps=%.3f return_GBps=%.3f effective_GBps=%.3f verify_ms=%.4f mismatches=0",
                    i, upMS, gpuUS/1000, dispatchMS, backMS, rtt, mb/upMS, mb/backMS, 2*mb/rtt, verifyMS))
            }
        }
        if c.master {
            rtts.sort()
            print("verifiedFloats=\(c.bytes/4*c.rounds) verifiedTailBytes=\(c.bytes%4*c.rounds) padding=ok mismatches=0",
                  "RTT_p50_ms=\(rtts[(rtts.count-1)/2]) RTT_max_ms=\(rtts.last!)")
        }
        print("mode=\(c.slab ? "slab" : "direct") gpuCopies=\(staging?.copyCount ?? 0)")
        print("PASS rounds=\(c.rounds)")
    }

    // Terminal display stub. Never wait on a CQ, a TCP socket or a GPU fence.
    func monitor() throws {
        Thread.detachNewThread { [self] in
            do {
                try run()
                status.store(1, ordering: .releasing)
            } catch {
                print("Network owner:", error)
                status.store(-1, ordering: .releasing)
            }
        }
        var presentation = Presentation()
        var ticks = 0, reused = 0, faded = 0, local = 0, maxPoll: UInt64 = 0
        var latest: Float = 0, shown: Float = 0
        while true {
            let start = now()
            let state = status.load(ordering: .acquiring)
            if let ticket = ring.tryLatest(after: presentation.sequence) {
                let ptr = pool.outputs[ticket.slot].address
                latest = c.bytes >= 4 ? ptr.load(as: Float.self) : Float(ptr.load(as: UInt8.self))
                let source = stamps[ticket.slot].value.load(ordering: .relaxed)
                presentation.accept(ticket.sequence, at: source)
                ring.release(ticket) // Real GPU consumers release in a local completion handler.
            } else if presentation.sequence != nil { reused += 1 }
            let weight = presentation.remoteWeight(at: start)
            shown = latest * Float(weight) // local demonstration value = 0
            if presentation.sequence != nil {
                if weight < 1 && weight > 0 { faded += 1 }
                if weight == 0 { local += 1 }
                maxPoll = max(maxPoll, now()-start)
                ticks += 1
            }
            if state > 0 || (state < 0 && weight == 0) { break }
            usleep(8333)
        }
        print("simulatedTicks=\(ticks) reused=\(reused) fading=\(faded) local=\(local) last=\(shown) maxPollNs=\(maxPoll)")
        guard status.load(ordering: .acquiring) == 1 else { throw BusError("Session failed, local display active") }
    }
}

do {
    if CommandLine.arguments.contains("--help") { print(Config.usage); exit(0) }
    let links = try Config.endpoints(CommandLine.arguments)
    let config = links[0]
    if config.workload == "tiles" {
        try runTiles(links)
    } else if links.count == 2 {
        try runDualResident(config, links[1])
    } else if config.resident {
        try ResidentRun(config).start()
    } else {
        let s = try Session(config)
        if s.c.master { try s.monitor() } else { try s.run() }
    }
} catch { print("ERROR:", error); exit(1) }
