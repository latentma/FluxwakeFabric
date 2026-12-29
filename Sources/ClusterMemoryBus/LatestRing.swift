import Synchronization

// Single serial producer and single render consumer. Completions may release
// their own tickets on other threads. Each session gets a fresh ring.
public final class LatestRing: Sendable {
    public struct Ticket: Sendable {
        public let sequence: UInt64
        public var slot: Int { Int(sequence % UInt64(owner.slots.count)) }
        fileprivate let owner: LatestRing
    }

    private final class Slot: Sendable { let state = Atomic<UInt64>(0) }
    private let slots: [Slot]
    // Zero = free. Low two bits 1 = producing, 2 = ready, 3 = GPU lease.
    // Never reuse a sequence within this session. No retry loops on render.
    public init(doubleBuffered: Bool = false) { slots = doubleBuffered ? [Slot(), Slot()] : [Slot(), Slot(), Slot()] }

    public func tryReserve(_ sequence: UInt64) -> Ticket? {
        guard sequence < 1 << 62 else { return nil }
        let ticket = Ticket(sequence: sequence, owner: self)
        let state = slots[ticket.slot]
        let old = state.state.load(ordering: .acquiring)
        guard old == 0 || (old & 3 == 2 && old >> 2 < sequence),
              state.state.compareExchange(expected: old, desired: sequence << 2 | 1,
                                          ordering: .acquiringAndReleasing).exchanged else { return nil }
        return ticket
    }

    @discardableResult public func cancel(_ t: Ticket) -> Bool { change(t, 1, 0) }
    @discardableResult public func publish(_ t: Ticket) -> Bool { change(t, 1, 2) }
    @discardableResult public func release(_ t: Ticket) -> Bool { change(t, 3, 0) }

    private func change(_ t: Ticket, _ from: UInt64, _ to: UInt64) -> Bool {
        guard t.owner === self else { return false }
        let base = t.sequence << 2
        return slots[t.slot].state.compareExchange(expected: base | from,
            desired: to == 0 ? 0 : base | to, ordering: .acquiringAndReleasing).exchanged
    }

    public func tryLatest(after last: UInt64?) -> Ticket? {
        var best: UInt64 = 0
        for slot in slots {
            let value = slot.state.load(ordering: .acquiring)
            if value & 3 == 2 && value > best { best = value }
        }
        guard best != 0, last.map({ best >> 2 > $0 }) ?? true else { return nil }
        let t = Ticket(sequence: best >> 2, owner: self)
        return change(t, 2, 3) ? t : nil
    }
}

// Display-only weight. No change in simulation precision or tick advancement.
public struct Presentation {
    public private(set) var sequence: UInt64?
    private var updated: UInt64 = 0
    public init() {}
    public mutating func accept(_ seq: UInt64, at ns: UInt64) {
        if let sequence, seq <= sequence { return }
        sequence = seq
        updated = ns
    }
    public func remoteWeight(at ns: UInt64) -> Double {
        guard sequence != nil, ns >= updated else { return 0 }
        let t = min(1, max(0, (Double(ns-updated)-100_000_000)/250_000_000))
        return 1 - t*t*(3-2*t)
    }
}
