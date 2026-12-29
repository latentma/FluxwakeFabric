/// One 64-byte body inside the existing ordered 96-byte control record.
/// A job can move to another link on loss. A sequence is local to one QP.
public struct TileCommand: Sendable, Equatable {
    public enum Kind: UInt32, Sendable { case run = 1, finish, ping }
    public let kind: Kind
    public let session: UInt64
    public let link, sequence, job: UInt32
    public private(set) var acknowledged = false
    public private(set) var gpuNS: UInt64 = 0

    public init(_ kind: Kind, session: UInt64, link: UInt32, sequence: UInt32, job: UInt32 = .max) {
        self.kind = kind
        self.session = session
        self.link = link
        self.sequence = sequence
        self.job = job
    }

    public func reply(gpuNS: UInt64 = 0) -> Self {
        var copy = self
        copy.acknowledged = true
        copy.gpuNS = gpuNS
        return copy
    }

    public func checkReply(_ reply: Self) throws {
        guard !acknowledged, reply == self.reply(gpuNS: reply.gpuNS),
              (reply.gpuNS > 0) == (kind == .run)
        else { throw BusError("Invalid tile acknowledgment") }
    }

    public func checkRequest(session bound: UInt64?, link id: UInt32, next: UInt32, jobs: UInt32) throws {
        guard !acknowledged, gpuNS == 0, session > 0, bound == nil || session == bound,
              link == id, sequence == next, next <= jobs,
              kind == .run ? (next < jobs && job < jobs) : job == .max
        else { throw BusError("Unexpected tile session, link, sequence or job") }
    }

    var words: [UInt32] {
        [0x54494c31, kind.rawValue, UInt32(session >> 32), UInt32(truncatingIfNeeded: session),
         link, sequence, job, acknowledged ? 1 : 0, UInt32(gpuNS >> 32),
         UInt32(truncatingIfNeeded: gpuNS), 0, 0, 0, 0, 0, 0]
    }

    init(words w: [UInt32]) throws {
        guard w.count == 16, w[0] == 0x54494c31, let kind = Kind(rawValue: w[1]),
              w[7] <= 1, w[10...].allSatisfy({ $0 == 0 })
        else { throw BusError("Malformed tile control record") }
        self.init(kind, session: UInt64(w[2]) << 32 | UInt64(w[3]), link: w[4], sequence: w[5], job: w[6])
        acknowledged = w[7] == 1
        gpuNS = UInt64(w[8]) << 32 | UInt64(w[9])
    }
}
