import Testing
@testable import ClusterMemoryBus

@Test func residentCodec() throws {
    let message = ResidentCommand(.step, session: 0xfedcba9876543210, tick: 5, size: 128,
                                  dense: true, offset: 112, count: 16, view: 32, width: 16, increment: 2)
    let ack = message.reply(gpuNS: 8_000_000_123, returnNS: 9_000_000_135)
    try message.checkReply(ResidentCommand(words: ack.words))
    #expect(throws: BusError.self) { try message.checkReply(message) }
    #expect(throws: BusError.self) { try message.checkReply(message.reply()) }
    var tampered = ack.words
    tampered[3] ^= 1
    #expect(throws: BusError.self) { try message.checkReply(ResidentCommand(words: tampered)) }
    tampered[11] = 2
    #expect(throws: BusError.self) { try ResidentCommand(words: tampered) }
    #expect(throws: BusError.self) { try ResidentCommand(words: []) }
}

@Test func rejectBadResidentSequence() throws {
    var t = try ResidentTimeline(size: 128, limit: 16, steps: 2, dense: false)
    let seed = ResidentCommand(.seed, session: 7, tick: 0, size: 128, dense: false, width: 16)
    let patch = ResidentCommand(.step, session: 7, tick: 0, size: 128, dense: false,
                                offset: 112, count: 16, view: 0, width: 16, increment: 3)
    let audit = ResidentCommand(.audit, session: 7, tick: 2, size: 128, dense: false)
    #expect(throws: BusError.self) { try t.accept(patch) }
    try t.accept(seed)
    for invalid in [seed, patch.reply(), audit,
                    ResidentCommand(.step, session: 7, tick: 0, size: 128, dense: false,
                                    offset: .max, count: 8, width: 1, increment: 1),
                    ResidentCommand(.step, session: 7, tick: 0, size: 128, dense: false,
                                    count: .max, width: .max, increment: 1),
                    ResidentCommand(.step, session: 7, tick: 0, size: 128, dense: false,
                                    view: 113, width: 16, increment: 1)] {
        #expect(throws: BusError.self) { try t.accept(invalid) }
    }
    try t.accept(patch)
    #expect(throws: BusError.self) { try t.accept(patch) }
    try t.accept(ResidentCommand(.step, session: 7, tick: 1, size: 128, dense: false,
                                 view: 112, width: 16, increment: 1))
    try t.accept(audit)
    #expect(t.finished)
    #expect(throws: BusError.self) { try t.accept(audit) }
}

@Test func generationAndLeaseRecovery() throws {
    var t = try ResidentTimeline(size: 64, limit: 8, steps: 9, dense: false, previous: 44)
    #expect(throws: BusError.self) {
        try t.accept(ResidentCommand(.seed, session: 44, tick: 3, size: 64, dense: false, width: 8))
    }
    try t.accept(ResidentCommand(.seed, session: 45, tick: 3, size: 64, dense: false, width: 8))
    #expect(throws: BusError.self) {
        try t.accept(ResidentCommand(.step, session: 44, tick: 3, size: 64, dense: false,
                                     width: 8, increment: 1))
    }
    #expect(t.next == 3)
    let ring = LatestRing(doubleBuffered: true)
    let old = try #require(ring.tryReserve(3))
    #expect(ring.cancel(old))
    let new = try #require(ring.tryReserve(1 << 32 | 3))
    #expect(!ring.publish(old))
    #expect(!ring.cancel(old))
    #expect(ring.publish(new))
    #expect(!ring.cancel(new))
}
