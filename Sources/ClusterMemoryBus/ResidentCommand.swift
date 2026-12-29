/// A versioned operation on a resident FP32 vector. All ranges are in elements.
/// Seed binds the checkpoint, capacity and transfer mode. Step adds a global
/// increment plus an optional contiguous patch. Audit fetches the whole state.
public struct ResidentCommand: Equatable, Sendable {
    public enum Kind: UInt32, Sendable { case seed = 1, step, audit }
    public let kind: Kind
    public let session: UInt64
    public let tick, size, offset, count, view, width, increment: UInt32
    public let dense: Bool
    public private(set) var acknowledged = false
    public private(set) var gpuNS: UInt64 = 0
    public private(set) var returnNS: UInt64 = 0

    public init(_ kind: Kind, session: UInt64, tick: UInt32, size: UInt32, dense: Bool,
                offset: UInt32 = 0, count: UInt32 = 0, view: UInt32 = 0,
                width: UInt32 = 0, increment: UInt32 = 0) {
        self.kind = kind
        self.session = session
        self.tick = tick
        self.size = size
        self.dense = dense
        self.offset = offset
        self.count = count
        self.view = view
        self.width = width
        self.increment = increment
    }

    public func reply(gpuNS: UInt64 = 0, returnNS: UInt64 = 0) -> Self {
        var value = self
        value.acknowledged = true
        value.gpuNS = gpuNS
        value.returnNS = returnNS
        return value
    }

    public func checkReply(_ ack: Self) throws {
        guard !acknowledged, ack == reply(gpuNS: ack.gpuNS, returnNS: ack.returnNS),
              kind == .step ? (ack.gpuNS > 0 && ack.returnNS > 0) : (ack.gpuNS == 0 && ack.returnNS == 0)
        else { throw BusError("Wrong session, version or timing in response at tick \(tick)") }
    }

    // Fixed-size endian conversion is in CVerbsBridge. Never send Swift layout.
    var words: [UInt32] {
        [0x52455331, kind.rawValue | (acknowledged ? 0x80000000 : 0),
         UInt32(session >> 32), UInt32(truncatingIfNeeded: session), tick, size,
         offset, count, view, width, increment, dense ? 1 : 0,
         UInt32(gpuNS >> 32), UInt32(truncatingIfNeeded: gpuNS),
         UInt32(returnNS >> 32), UInt32(truncatingIfNeeded: returnNS)]
    }

    init(words w: [UInt32]) throws {
        guard w.count == 16, w[0] == 0x52455331, w[11] <= 1,
              let kind = Kind(rawValue: w[1] & 0x7fffffff)
        else { throw BusError("Unknown resident control record") }
        func pair(_ i: Int) -> UInt64 { UInt64(w[i]) << 32 | UInt64(w[i+1]) }
        self.init(kind, session: pair(2), tick: w[4], size: w[5], dense: w[11] == 1,
                  offset: w[6], count: w[7], view: w[8], width: w[9], increment: w[10])
        acknowledged = w[1] >> 31 != 0
        gpuNS = pair(12)
        returnNS = pair(14)
    }
}

/// Single serial owner. Reject a stale or overlapping command before issuing
/// any DMA or GPU write. An execution failure retires the entire timeline.
public struct ResidentTimeline: Sendable {
    public let size, limit, steps: UInt32
    public let dense: Bool
    public private(set) var session: UInt64?
    public private(set) var next: UInt32 = 0
    public private(set) var finished = false
    private let previous: UInt64?

    public init(size: UInt32, limit: UInt32, steps: UInt32, dense: Bool, previous: UInt64? = nil) throws {
        guard size > 0, limit > 0, limit <= size, (1...100_000).contains(steps)
        else { throw BusError("Invalid resident shape") }
        self.size = size
        self.limit = limit
        self.steps = steps
        self.dense = dense
        self.previous = previous
    }

    public mutating func accept(_ c: ResidentCommand) throws {
        guard !finished, !c.acknowledged, c.gpuNS == 0, c.returnNS == 0,
              c.size == size, c.dense == dense, c.session != 0
        else { throw BusError("Resident shape, direction or session error") }
        if c.kind == .seed {
            guard session == nil, c.session != previous, c.tick <= steps,
                  c.tick == 0 || previous != nil, c.width == limit, c.count == 0,
                  c.offset == 0, c.view == 0, c.increment == 0
            else { throw BusError("Invalid seed or reused generation") }
            session = c.session
            next = c.tick
            return
        }
        guard c.session == session else { throw BusError("Stale resident session") }
        guard c.tick == next
        else { throw BusError("Stale resident command tick=\(c.tick) expected=\(next)") }
        if c.kind == .audit {
            guard next == steps, c.offset == 0, c.count == 0, c.view == 0,
                  c.width == 0, c.increment == 0 else { throw BusError("Premature or malformed audit") }
            finished = true
            return
        }
        guard next < steps, (1...4).contains(c.increment),
              c.count <= limit, c.offset <= size - c.count,
              c.width > 0, c.width <= limit, c.view <= size - c.width
        else { throw BusError("Invalid resident range or step") }
        next += 1
    }
}
