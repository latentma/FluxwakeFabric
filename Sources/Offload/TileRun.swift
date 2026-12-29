import ClusterMemoryBus
import Darwin
import Foundation
import Metal
import MetalCore
import Synchronization

/// A single link owns these pages. Within each synchronous concurrentPerform,
/// lanes access disjoint 32-byte blocks. No CPU work overlaps DMA on a page.
private final class TilePages: @unchecked Sendable {
    let pool: SharedPool
    let device: MTLDevice
    let size: Int

    init(_ config: Config) throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw BusError("Metal unavailable") }
        device = gpu
        size = config.bytes
        pool = try SharedPool(device: gpu, length: size, doubleBuffered: false)
    }

    func connect(_ c: Config) throws -> ThunderboltChannel {
        let staging = c.slab ? try SlabPool(device: device, slots: 2,
            capacity: 3*ThunderboltChannel.chunk, timeoutMS: c.timeout) : nil
        return try ThunderboltChannel(master: c.master, reverse: c.reverse, host: c.host,
            local: c.local, port: c.port, bytes: size, rounds: UInt32(c.rounds),
            timeoutMS: UInt32(c.timeout), regions: [pool.input, pool.outputs[0]], staging: staging)
    }

    // All jobs have different inputs, including a retry on a different link
    // reproducing the *same* data for the original global job number.
    func fill(_ job: Int) {
        let salt = UInt32(job) &* 7919
        let blocks = size/32, lanes = size >= 1<<20 ? 4 : 1
        DispatchQueue.concurrentPerform(iterations: lanes) { lane in
            let address = self.pool.input.address
            let lower = blocks*lane/lanes, upper = blocks*(lane+1)/lanes
            var indices = SIMD8<UInt32>(0,1,2,3,4,5,6,7) &+ UInt32(lower*8)
            for b in lower..<upper {
                let data = ((indices &* 31) ^ (indices &>> 13) ^ salt) & 0x3fffff
                address.storeBytes(of: SIMD8<Float>(data), toByteOffset: b*32, as: SIMD8<Float>.self)
                indices &+= 8
            }
        }
        for i in blocks*8..<size/4 {
            let value = Float(((UInt32(i) &* 31) ^ (UInt32(i) >> 13) ^ salt) & 0x3fffff)
            pool.input.address.storeBytes(of: value, toByteOffset: i*4, as: Float.self)
        }
        pool.input.address.storeBytes(of: Float(job), as: Float.self)
    }

    func verify(_ job: Int) throws {
        let blocks = size/32, lanes = size >= 1<<20 ? 4 : 1
        let bad = Atomic<Bool>(false)
        DispatchQueue.concurrentPerform(iterations: lanes) { lane in
            let src = self.pool.input.address, dst = self.pool.outputs[0].address
            for b in (blocks*lane/lanes)..<(blocks*(lane+1)/lanes) {
                let input = src.load(fromByteOffset: b*32, as: SIMD8<Float>.self)
                let output = dst.load(fromByteOffset: b*32, as: SIMD8<Float>.self)
                if input * 2 + 1 != output {
                    bad.store(true, ordering: .relaxed)
                    return
                }
            }
        }
        for i in blocks*8..<size/4 {
            let x = pool.input.address.load(fromByteOffset: i*4, as: Float.self)
            let y = pool.outputs[0].address.load(fromByteOffset: i*4, as: Float.self)
            guard (x * 2 + 1).bitPattern == y.bitPattern else { throw BusError("Bad tail job=\(job) i=\(i)") }
        }
        // Expected values are finite, positive exact integers. Equality uniquely
        // determines all FP32 bits, with neither signed zero nor NaN possible.
        guard !bad.load(ordering: .relaxed) else { throw BusError("Bad tile job=\(job)") }
    }

    func execute(_ kernel: Affine, timeout: Int) throws -> UInt64 {
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<Result<Double,ComputeError>>(.failure(.execution))
        try kernel.submit(pool.input.buffer, pool.outputs[0].buffer, offset: 0, bytes: size) { outcome in
            result.withLock { $0 = outcome }
            done.signal()
        }
        guard done.wait(timeout: .now() + .milliseconds(timeout)) == .success
        else { throw BusError("Tile GPU timeout") }
        let ns = try result.withLock { try $0.get() } * 1000
        guard ns.isFinite, ns >= 1, ns < Double(UInt64.max) else { throw BusError("Missing Metal timing") }
        return UInt64(ns)
    }
}

private func runTileWorker(_ c: Config) throws {
    let pages = try TilePages(c)
    let kernel = try Affine(device: pages.device)
    let bus = try pages.connect(c)
    let fixture = ProcessInfo.processInfo.environment["OFFLOAD_TILE_TEST"]
    var session: UInt64?
    var sequence: UInt32 = 0
    var assigned = Set<UInt32>()
    print("tileWorker link=\(c.link) bytes=\(c.bytes) stallMs=\(c.stall) pid=\(getpid())")
    while true {
        let op = try bus.receiveTile()
        try op.checkRequest(session: session, link: UInt32(c.link), next: sequence, jobs: UInt32(c.rounds))
        session = op.session
        switch op.kind {
        case .finish:
            try bus.sendTile(op.reply())
            print("WORKER_PASS jobs=\(sequence)")
            return
        case .ping:
            try bus.sendTile(op.reply())
        case .run:
            guard assigned.insert(op.job).inserted else { throw BusError("Duplicate assignment") }
            _ = try bus.transfer(pool: 0, phase: sequence*2, sending: false)
            guard pages.pool.input.address.load(as: Float.self) == Float(op.job)
            else { throw BusError("Stale job marker") }
            if c.stall > 0 { usleep(useconds_t(c.stall*1000)) }
            let gpuNS = try pages.execute(kernel, timeout: c.timeout)
            if sequence == 8 && fixture == "exit" {
                print("injected tileExit job=\(op.job) session=\(op.session) seq=\(sequence)")
                fflush(nil)
                _exit(73) // Only this test process, after GPU and before reply.
            }
            _ = try bus.transfer(pool: 1, phase: sequence*2+1, sending: true)
            try bus.sendTile(op.reply(gpuNS: gpuNS))
            print("appliedTile job=\(op.job) session=\(op.session) seq=\(sequence) bytes=\(c.bytes) gpuNs=\(gpuNS)")
            sequence += 1
        }
    }
}

/// One summary per serial link. Only the final join reads these values.
/// Raw monotonic intervals are also emitted for independent offline replay.
private struct LinkReport: Sendable {
    var first = UInt64.max, last: UInt64 = 0
    var retired = false, fatal = false
}

private func runTileOwner(_ c: Config, index: Int, jobs: ShardQueue, ready: DispatchGroup) -> LinkReport {
    let session = UInt64.random(in: 1...UInt64.max)
    var report = LinkReport(), joined = false
    var active: Int?
    var begin: UInt64 = 0, start: UInt64 = 0, upEnd: UInt64 = 0
    // Retain the failed channel across the catch. Return the exact shard to
    // the queue *before* a potentially expensive ibv_destroy_qp/dereg_mr.
    var held: ThunderboltChannel?
    defer {
        withExtendedLifetime(held) {}
        let release = now()
        held = nil
        if report.retired {
            print("link=\(c.link) teardown session=\(session) startNs=\(release) endNs=\(now())")
        }
    }
    do {
        let pages = try TilePages(c)
        let bus = try pages.connect(c)
        held = bus
        try bus.enableBatchTrace()
        print("link=\(c.link) ready session=\(session) bind=\(c.local) host=\(c.host) port=\(c.port) atNs=\(now())")
        joined = true
        ready.leave()
        // A bounded start alignment only. A missing peer cannot pin this link.
        _ = ready.wait(timeout: .now() + .milliseconds(min(500, c.timeout/4)))
        var sequence: UInt32 = 0
        var lastTraffic = now()
        while true {
            guard let job = try jobs.claim(index) else {
                let ending = jobs.outstanding == 0
                if !ending && now()-lastTraffic < UInt64(c.timeout)*500_000 {
                    usleep(200)
                    continue
                }
                let control = TileCommand(ending ? .finish : .ping, session: session,
                                          link: UInt32(c.link), sequence: sequence)
                try bus.sendTile(control)
                try control.checkReply(bus.receiveTile())
                if ending { return report }
                lastTraffic = now()
                print("link=\(c.link) ping session=\(session) seq=\(sequence) atNs=\(lastTraffic)")
                continue
            }
            active = job
            begin = now()
            upEnd = 0
            pages.fill(job)
            let op = TileCommand(.run, session: session, link: UInt32(c.link),
                                 sequence: sequence, job: UInt32(job))
            start = now()
            try bus.sendTile(op)
            _ = try bus.transfer(pool: 0, phase: sequence*2, sending: true)
            upEnd = now()
            let returning = now()
            _ = try bus.transfer(pool: 1, phase: sequence*2+1, sending: false)
            let ack = try bus.receiveTile()
            try op.checkReply(ack)
            let end = now()
            try pages.verify(job)
            try jobs.commit(index, job: job)
            let committed = now()
            active = nil
            lastTraffic = end
            report.first = min(report.first, begin)
            report.last = committed
            func windows(_ sending: Bool) -> String {
                bus.batchTrace(sending: sending).map { "\($0.start)-\($0.end)" }.joined(separator: ",")
            }
            print("link=\(c.link) tile job=\(job) session=\(session) seq=\(sequence) bytes=\(c.bytes) beginNs=\(begin) startNs=\(start) upEndNs=\(upEnd) returnStartNs=\(returning) endNs=\(end) commitNs=\(committed) gpuNs=\(ack.gpuNS) mismatches=0 txWindows=\(windows(true)) rxWindows=\(windows(false))")
            sequence += 1
        }
    } catch {
        if !joined { ready.leave() }
        report.retired = true
        // Reassign only uncommitted work. Integrity/protocol errors remain
        // visible as a failing run even if the surviving worker recomputes it.
        report.fatal = (error as? BusError)?.retryable != true
        let at = now()
        do { try jobs.retire(index) } catch { report.fatal = true }
        print("link=\(c.link) retired session=\(session) job=\(active ?? -1) atNs=\(at) beginNs=\(begin) startNs=\(start) upEndNs=\(upEnd) reason=\(error)")
        return report
    }
}

func runTiles(_ endpoints: [Config]) throws {
    let c = endpoints[0]
    guard c.master else { return try runTileWorker(c) }
    let jobs = try ShardQueue(jobs: c.rounds, workers: endpoints.count, policy: c.policy)
    let reports = Mutex([LinkReport]())
    let ready = DispatchGroup(), finished = DispatchGroup()
    print("fleet pid=\(getpid()) links=\(endpoints.count) bytes=\(c.bytes) jobs=\(c.rounds) policy=\(c.policy.rawValue)")
    for _ in endpoints { ready.enter() }
    for (i, endpoint) in endpoints.enumerated() {
        finished.enter()
        Thread.detachNewThread {
            let report = runTileOwner(endpoint, index: i, jobs: jobs, ready: ready)
            reports.withLock { $0.append(report) }
            finished.leave()
        }
    }
    // Offline CLI join only. The resident display path never enters this code.
    finished.wait()
    let result = reports.withLock { $0 }
    let lost = result.filter { $0.retired }.count
    guard jobs.completed == c.rounds, result.count == endpoints.count, lost < endpoints.count,
          result.allSatisfy({ !$0.fatal }), let first = result.map({ $0.first }).min(),
          let last = result.map({ $0.last }).max(), first < last
    else { throw BusError("Incomplete or invalid tile run committed=\(jobs.completed) lost=\(lost)") }
    let payload = UInt64(c.bytes)*2*UInt64(jobs.completed)
    let share = jobs.counts.map(String.init).joined(separator: ",")
    print("FLEET_PASS committed=\(jobs.completed) lost=\(lost) firstNs=\(first) lastNs=\(last) bytes=\(payload) counts=\(share) GBps=\(Double(payload)/Double(last-first))")
}
