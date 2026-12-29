import ClusterMemoryBus
import Darwin
import MetalCore
import Synchronization

/// Single-call lines keep the two network owners distinguishable. Keep the
/// original pair format byte-compatible for the existing evidence tools.
struct ResidentTrace: Sendable {
    let link: Int?

    func write(_ line: String) {
        if let link { print("link=\(link) \(line) stampNs=\(now())") }
        else { print(line) }
    }
}

/// One background producer, one display consumer. The ticket exclusively
/// owns the metadata and underlying MTLBuffer until the reader releases it.
final class ResidentDisplay: @unchecked Sendable {
    private final class Snapshot {
        var page: SharedPages?
        var offset = 0
        var created: UInt64 = 0
    }
    private let trace: ResidentTrace
    private let slots = [Snapshot(), Snapshot()]
    private let ring = LatestRing(doubleBuffered: true)
    private let observed = Atomic<UInt64>(0)
    private let status = Atomic<Int>(0)

    // Only the shared 120 Hz consumer accesses the following state. Nothing
    // in its sampling path loops over packets or waits for an owner.
    private var presentation = Presentation()
    private var samples = [(sequence: UInt64, consumed: UInt64, age: UInt64)]()
    private var latest: Float = 0, displayed: Float = 0
    private var polls = 0, local = 0, fading = 0
    private var firstLocal: UInt64 = 0, maxPoll: UInt64 = 0
    private var complete = false

    init(trace: ResidentTrace) { self.trace = trace }

    func reserve(_ sequence: UInt64) throws -> LatestRing.Ticket {
        let limit = now() + 100_000_000
        repeat {
            if let t = ring.tryReserve(sequence) { return t }
            usleep(100)
        } while now() < limit
        throw BusError("No free output slot")
    }

    func cancel(_ ticket: LatestRing.Ticket) { ring.cancel(ticket) }
    func publish(_ ticket: LatestRing.Ticket, page: SharedPages, byteOffset: Int, created: UInt64) throws {
        let slot = slots[ticket.slot]
        slot.page = page
        slot.offset = byteOffset
        slot.created = created
        guard ring.publish(ticket) else { throw BusError("Retired result ticket") }
    }

    // Final audit reuses both slabs. First give the display a chance to read
    // the final result, then take both leases. Only the network owner waits.
    func retire(attempt: Int, lastTick: Int) throws {
        let base = UInt64(attempt) << 32
        let deadline = now() + 30_000_000
        while observed.load(ordering: .acquiring) < base + UInt64(lastTick) + 1 && now() < deadline {
            usleep(200)
        }
        for i in 0..<2 {
            let t = try reserve(base + 0xffff_fffe + UInt64(i))
            slots[t.slot].page = nil
            ring.cancel(t)
        }
    }

    func finish(success: Bool) { status.store(success ? 1 : -1, ordering: .releasing) }

    var succeeded: Bool { status.load(ordering: .acquiring) == 1 }

    // One nonblocking pass. A failed shard keeps fading independently, then
    // contributes local-only samples while a healthy sibling continues.
    private func sample() -> Bool {
        if complete { return true }
        let begin = now()
        let done = status.load(ordering: .acquiring)
        if let t = ring.tryLatest(after: presentation.sequence) {
            let s = slots[t.slot]
            latest = s.page!.address.load(fromByteOffset: s.offset, as: Float.self)
            let consumed = now()
            presentation.accept(t.sequence, at: s.created)
            samples.append((t.sequence, consumed, consumed-s.created))
            ring.release(t)
            observed.store(t.sequence + 1, ordering: .releasing)
        }
        let at = now()
        let weight = presentation.remoteWeight(at: at)
        displayed = latest * Float(weight)
        if presentation.sequence != nil {
            polls += 1
            if weight == 0 {
                if firstLocal == 0 { firstLocal = at }
                local += 1
            } else if weight < 1 { fading += 1 }
            maxPoll = max(maxPoll, now()-begin)
        }
        complete = done == 1
        return complete || (done == -1 && weight == 0)
    }

    // One real sampling loop even with two owners. Never short circuit on a
    // busy or failed first channel. The only wait advances the local timer.
    static func monitor(_ displays: [ResidentDisplay], steps: Int, clock: FrameClock)
        -> (polls: Int, maxPollNs: UInt64) {
        for d in displays { d.samples.reserveCapacity(steps) }
        var next = now(), maxPass: UInt64 = 0
        var count = 0
        while true {
            let begin = now()
            var finished = true
            for d in displays {
                if !d.sample() { finished = false }
            }
            maxPass = max(maxPass, now()-begin)
            count += 1
            if finished { break }
            if clock.lead > 0 {
                next = clock.next(after: max(next, now()), consumer: true)
                clock.wait(until: next)
            } else {
                next += FrameClock.period
                let current = now()
                if current < next { usleep(useconds_t((next-current)/1000)) }
                else { next = current }
            }
        }
        for d in displays { d.report() }
        return (count, maxPass)
    }

    private func report() {
        // Write observations after the loop, never on the sampling path.
        for sample in samples {
            trace.write("observed tick=\(sample.sequence & 0xffff_ffff) attempt=\(sample.sequence >> 32) atNs=\(sample.consumed) ageNs=\(sample.age)")
        }
        let newAges = samples.map { $0.age }
        let extra = trace.link == nil ? "" : " firstLocalNs=\(firstLocal)"
        trace.write("consumer polls=\(polls) observed=\(newAges.count) fading=\(fading) local=\(local) maxPollNs=\(maxPoll) last=\(displayed)" +
                    " ageP50Ns=\(rank(newAges,50)) ageP99Ns=\(rank(newAges,99))\(extra)")
    }
}

func rank(_ values: [UInt64], _ percent: Int) -> UInt64 {
    values.isEmpty ? 0 : values.sorted()[(values.count * percent - 1)/100]
}
