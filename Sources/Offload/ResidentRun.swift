import ClusterMemoryBus
import Darwin
import Foundation
import Metal
import MetalCore
import Synchronization

/// Only the network thread mutates the session. The display accesses snapshots
/// via ResidentDisplay leases and never touches the channel or the GPU queue.
final class ResidentRun: @unchecked Sendable {
    private let c: Config
    private let gpu: MTLDevice
    private let display: ResidentDisplay
    private let trace: ResidentTrace
    private let base: Int
    private var activeSession: UInt64 = 0
    private let clock: FrameClock
    private let fixture = ProcessInfo.processInfo.environment["OFFLOAD_RESIDENT_TEST"]
    private var attempt = 0
    private var previous: UInt64?
    private var up = 0, down = 0
    private var rtts = [UInt64](), publications = [UInt64]()
    private var elements: UInt32 { UInt32(c.bytes/4) }
    private var limit: UInt32 { UInt32(c.patchBytes/4) }

    init(_ c: Config, clock: FrameClock? = nil, link: Int? = nil, base: Int = 0) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw BusError("No Metal device") }
        self.c = c
        self.clock = clock ?? FrameClock(lead: UInt64(c.leadUS)*1000)
        self.base = base
        trace = ResidentTrace(link: link)
        display = ResidentDisplay(trace: trace)
        gpu = device
    }

    private func describe() {
        trace.write("resident role=\(c.master ? "master" : "worker") mode=\(c.workload) bytes=\(c.bytes) patch=\(c.patchBytes) steps=\(c.rounds) hz=\(c.hz) leadUs=\(c.leadUS) mapped=\(c.mapped ? 1 : 0) device=\(gpu.name)")
        if trace.link != nil {
            trace.write("shard base=\(base) elements=\(elements) bind=\(c.local) host=\(c.host) port=\(c.port)")
        }
    }

    func start() throws {
        if c.master {
            try Self.startMasters([self])
        } else {
            describe()
            try run()
            print("RESIDENT_PASS steps=\(c.rounds)")
        }
    }

    // No per-step barrier. A slow seed, timeout or retry belongs exclusively
    // to one owner. Joining is implicit in the terminal monitor's exit check.
    fileprivate static func startMasters(_ owners: [ResidentRun]) throws {
        for owner in owners {
            owner.describe()
            Thread.detachNewThread { owner.runOwner() }
        }
        let result = ResidentDisplay.monitor(owners.map { $0.display },
            steps: owners[0].c.rounds, clock: owners[0].clock)
        let passed = owners.filter { $0.display.succeeded }
        for owner in passed {
            owner.trace.write("RESIDENT_PASS steps=\(owner.c.rounds)")
        }
        if owners.count == 1 {
            guard passed.count == 1 else { throw BusError("Session retired") }
            return
        }
        print("dualResident links=\(owners.count) complete=\(passed.count) failed=\(owners.count-passed.count) polls=\(result.polls) maxPollNs=\(result.maxPollNs) pid=\(getpid())")
        guard passed.count == owners.count else {
            throw BusError("Degraded resident run, incomplete shards excluded")
        }
        print("DUAL_RESIDENT_PASS")
    }

    private func runOwner() {
        do {
            try run()
            display.finish(success: true)
        } catch {
            if trace.link == nil {
                print("Owner failed:", error)
            } else {
                trace.write("failed committed=\(publications.count) session=\(activeSession) atNs=\(now()) reason=\(error)")
            }
            display.finish(success: false)
        }
    }

    private func run() throws {
        let reference = c.master ? try ResidentReference(c, gpu, base: base) : nil
        let begin = now()
        while true {
            do {
                if let reference { try master(reference) }
                else { try worker() }
                break
            } catch let e as BusError where e.retryable && attempt < c.retries {
                // Discard even a partially executed worker state. Only the
                // master's last acknowledged and verified snapshot may seed it.
                attempt += 1
                trace.write("recover attempt=\(attempt) committed=\(reference?.tick ?? -1) reason=\(e)")
                usleep(100_000)
            }
        }
        if c.master {
            let over = publications.filter { $0 > 8_333_333 }.count
            trace.write("stream up=\(up) down=\(down) attempts=\(attempt+1) wallNs=\(now()-begin)" +
                        " rttP50Ns=\(rank(rtts,50)) rttP99Ns=\(rank(rtts,99))" +
                        " publishP50Ns=\(rank(publications,50)) publishP99Ns=\(rank(publications,99)) overBudget=\(over)")
        }
    }

    private func makeSlabs() throws -> SlabPool {
        try SlabPool(device: gpu, slots: 2, capacity: 3*ThunderboltChannel.chunk, timeoutMS: c.timeout)
    }

    private func connect(_ pages: [SharedPages], _ slabs: SlabPool) throws -> ThunderboltChannel {
        return try ThunderboltChannel(master: c.master, reverse: c.reverse, host: c.host, local: c.local,
            port: c.port, bytes: c.bytes, rounds: UInt32(c.rounds), timeoutMS: UInt32(c.timeout),
            regions: pages, staging: slabs)
    }

    private func master(_ ref: ResidentReference) throws {
        let session = UInt64.random(in: 1...UInt64.max)
        activeSession = session
        ref.materializeCheckpoint()
        // The patch buffer doubles as the final full readback, never displayed.
        let scratch = try SharedPages(device: gpu, length: c.bytes)
        if c.dense { memset(scratch.address, 0, c.bytes) }
        let slabs = try makeSlabs()
        let output = c.mapped ? slabs.pages : try (0..<2).map { _ in
            try SharedPages(device: gpu, length: c.dense ? c.bytes : c.patchBytes)
        }
        for p in [scratch] + output {
            _ = p.address.bindMemory(to: Float.self, capacity: p.capacity/4)
        }
        let bus = try connect([ref.state, scratch] + (c.mapped ? [] : output), slabs)
        let seed = ResidentCommand(.seed, session: session, tick: UInt32(ref.tick), size: elements,
                                   dense: c.dense, width: limit)
        let initial = now()
        try bus.send(seed)
        _ = try bus.transfer(pool: 0, phase: 0, sending: true)
        try seed.checkReply(bus.receive())
        trace.write("seed session=\(session) tick=\(ref.tick) bytes=\(c.bytes) ns=\(now()-initial)")
        let seededCopies = slabs.copyCount
        let interval = c.hz > 0 ? UInt64(1_000_000_000 / c.hz) : 0
        var due = c.leadUS > 0 ? clock.next(after: now(), consumer: false) : now()
        while ref.tick < c.rounds {
            if c.leadUS > 0 {
                clock.wait(until: due)
            } else {
                let current = now()
                if current < due { usleep(useconds_t((due-current)/1000)) }
            }
            let source = now()
            let deadline = due + clock.lead
            due = c.leadUS > 0 ? clock.next(after: max(due, source), consumer: false) : max(due + interval, source)
            let tick = ref.tick
            let ticket = try display.reserve((UInt64(attempt) << 32) | UInt64(tick))
            var published = false
            defer { if !published { display.cancel(ticket) } }
            // Upload directly from the leased page. The same slot becomes the
            // receive target only after all local WCs and the remote Drain ACK.
            var op = ref.operation(session, patch: c.mapped ? output[ticket.slot] : scratch)
            if attempt == 0 && tick == 1 && (fixture == "stale" || fixture == "session" || fixture == "range") {
                op = ResidentCommand(.step, session: fixture == "session" ? session ^ 1 : session,
                    tick: fixture == "stale" ? 0 : 1, size: elements, dense: c.dense,
                    offset: fixture == "range" ? .max : op.offset, count: op.count,
                    view: op.view, width: op.width, increment: op.increment)
            }
            let sent = c.dense ? c.bytes : Int(op.count)*4
            let received = c.dense ? c.bytes : Int(op.width)*4
            let phase = UInt32(1 + tick*2)
            let start = now()
            try bus.send(op)
            if sent > 0 {
                if c.mapped { _ = try bus.slot(ticket.slot, length: sent, phase: phase, sending: true) }
                else { _ = try bus.slice(pool: 1, length: sent, phase: phase, sending: true) }
            }
            let uploaded = now()
            if c.mapped { _ = try bus.slot(ticket.slot, length: received, phase: phase+1, sending: false) }
            else { _ = try bus.slice(pool: 2+ticket.slot, length: received, phase: phase+1, sending: false) }
            let ack = try bus.receive()
            try op.checkReply(ack)
            let rtt = now()-start
            try ref.checkAndCommit(op, output: output[ticket.slot])
            if c.dense && op.count > 0 {
                memset(scratch.address.advanced(by: Int(op.offset)*4), 0, Int(op.count)*4)
            }
            try display.publish(ticket, page: output[ticket.slot],
                byteOffset: c.dense ? Int(op.view)*4 : 0, created: source)
            published = true
            let publishedAt = now()
            let elapsed = publishedAt-source
            up += sent
            down += received
            rtts.append(rtt)
            publications.append(elapsed)
            trace.write("step tick=\(tick) session=\(session) offset=\(op.offset) count=\(op.count) view=\(op.view) width=\(op.width) inc=\(op.increment)" +
                        " up=\(sent) down=\(received) upNs=\(uploaded-start) gpuNs=\(ack.gpuNS) returnNs=\(ack.returnNS)" +
                        " rttNs=\(rtt) targetNs=\(deadline) sourceNs=\(source) publishNs=\(elapsed) verified=\(op.width)")
        }
        trace.write("copies session=\(session) seed=\(seededCopies) steady=\(slabs.copyCount-seededCopies)")
        if c.mapped { try display.retire(attempt: attempt, lastTick: c.rounds-1) }
        let audit = ResidentCommand(.audit, session: session, tick: UInt32(ref.tick), size: elements, dense: c.dense)
        let t = now()
        try bus.send(audit)
        _ = try bus.transfer(pool: 1, phase: UInt32(1+c.rounds*2), sending: false)
        try audit.checkReply(bus.receive())
        let arrived = now()
        let sum = try ref.audit(scratch)
        trace.write("audit session=\(session) tick=\(ref.tick) bytes=\(c.bytes) transferNs=\(arrived-t) verifyNs=\(now()-arrived) verified=\(elements) sum=\(sum) mismatches=0")
    }

    private func worker() throws {
        let slabs = try makeSlabs()
        let compute = try ResidentCompute(device: gpu, elements: Int(elements),
            patchCapacity: Int(c.dense ? elements : limit),
            mappedPatch: c.mapped ? slabs.pages[0] : nil, mappedView: c.mapped ? slabs.pages[1] : nil)
        let bus = try connect(c.mapped ? [compute.state] : [compute.state, compute.patch], slabs)
        var seededCopies = 0
        var timeline = try ResidentTimeline(size: elements, limit: limit, steps: UInt32(c.rounds),
                                             dense: c.dense, previous: previous)
        while !timeline.finished {
            let op = try bus.receive()
            try timeline.accept(op)
            switch op.kind {
            case .seed:
                previous = op.session
                _ = try bus.transfer(pool: 0, phase: 0, sending: false)
                try bus.send(op.reply())
                seededCopies = slabs.copyCount
                print("loaded session=\(op.session) tick=\(op.tick)")
            case .step:
                let phase = 1+op.tick*2
                let payload = c.dense ? c.bytes : Int(op.count)*4
                if payload > 0 {
                    if c.mapped { _ = try bus.slot(0, length: payload, phase: phase, sending: false) }
                    else { _ = try bus.slice(pool: 1, length: payload, phase: phase, sending: false) }
                }
                if op.tick == 1 && attempt == 0 && c.stall > 0 { usleep(useconds_t(c.stall*1000)) }
                let gpuNS = try execute(compute, op)
                if attempt == 0 && op.tick == 60 && fixture == "exit" {
                    // Process loss after GPU execution and before the command
                    // has an ACK. Deliberately skip normal channel teardown.
                    print("injected exitAfterGPU tick=\(op.tick) session=\(op.session)")
                    fflush(nil)
                    _exit(73)
                }
                if attempt == 0 && op.tick == 2 && fixture == "drop" {
                    print("injected dropAfterGPU tick=\(op.tick) session=\(op.session)")
                    throw BusError("Worker disconnect before response", retryable: true)
                }
                let offset = c.dense ? 0 : Int(op.view)*4
                let length = c.dense ? c.bytes : Int(op.width)*4
                let back: Double
                if c.mapped { back = try bus.slot(1, length: length, phase: phase+1, sending: true) }
                else { back = try bus.slice(pool: 0, offset: offset, length: length, phase: phase+1, sending: true) }
                try bus.send(op.reply(gpuNS: gpuNS, returnNS: UInt64(back*1e6)))
                print("applied tick=\(op.tick) session=\(op.session) gpuNs=\(gpuNS) up=\(payload) down=\(length)")
            case .audit:
                trace.write("copies session=\(op.session) seed=\(seededCopies) steady=\(slabs.copyCount-seededCopies)")
                if fixture == "corrupt" {
                    // Test that the final check covers elements outside the last ROI.
                    compute.state.address.storeBytes(of: Float(-1), as: Float.self)
                }
                _ = try bus.transfer(pool: 0, phase: 1+op.tick*2, sending: true)
                try bus.send(op.reply())
                print("returned session=\(op.session) tick=\(op.tick)")
            }
        }
    }

    private func execute(_ compute: ResidentCompute, _ op: ResidentCommand) throws -> UInt64 {
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<Result<UInt64,ComputeError>>(.failure(.execution))
        try compute.submit(offset: op.offset, count: op.count, base: c.dense ? op.offset : 0,
                           increment: op.increment, view: op.view, width: c.mapped ? op.width : 0) { outcome in
            result.withLock { $0 = outcome }
            done.signal()
        }
        guard done.wait(timeout: .now() + .milliseconds(c.timeout)) == .success
        else { throw BusError("Resident GPU timeout") }
        return try result.withLock { try $0.get() }
    }
}

/// Shard identity stays pinned across attempts. Only the clock and the
/// display polling loop are shared by these independent resident timelines.
func runDualResident(_ first: Config, _ second: Config) throws {
    guard first.master, second.master, first.resident, second.resident,
          first.rounds == second.rounds, first.hz == second.hz, first.leadUS == second.leadUS
    else { throw BusError("Dual resident owners need matching steps and clock") }
    let clock = FrameClock(lead: UInt64(first.leadUS)*1000)
    let a = try ResidentRun(first, clock: clock, link: 1)
    let b = try ResidentRun(second, clock: clock, link: 2, base: first.bytes/4)
    try ResidentRun.startMasters([a, b])
}
