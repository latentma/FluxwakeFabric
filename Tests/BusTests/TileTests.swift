import Testing
@testable import ClusterMemoryBus

@Test func tileIdentityAndDirection() throws {
    let op = TileCommand(.run, session: 0x123456789abcdef, link: 2, sequence: 4, job: 7)
    try TileCommand(words: op.words).checkRequest(session: op.session, link: 2, next: 4, jobs: 8)
    #expect(throws: BusError.self) { try op.checkRequest(session: 1, link: 2, next: 4, jobs: 8) }
    #expect(throws: BusError.self) { try op.checkRequest(session: nil, link: 1, next: 4, jobs: 8) }
    #expect(throws: BusError.self) { try op.checkRequest(session: nil, link: 2, next: 3, jobs: 8) }
    #expect(throws: BusError.self) { try op.checkRequest(session: nil, link: 2, next: 4, jobs: 7) }
    #expect(throws: BusError.self) { try op.checkReply(op.reply()) }
    let reply = op.reply(gpuNS: 9_876_543_210)
    try op.checkReply(TileCommand(words: reply.words))
    #expect(throws: BusError.self) { try reply.checkRequest(session: nil, link: 2, next: 4, jobs: 8) }
    #expect(throws: BusError.self) { try ResidentCommand(words: reply.words) }
    for i in [0, 1, 2, 3, 4, 5, 6, 7, 15] {
        var changed = reply.words
        changed[i] ^= 1
        #expect(throws: BusError.self) { try op.checkReply(TileCommand(words: changed)) }
    }
    for kind in [TileCommand.Kind.finish, .ping] {
        let end = TileCommand(kind, session: 42, link: 1, sequence: 4)
        try end.checkRequest(session: 42, link: 1, next: 4, jobs: 4)
        try end.checkReply(end.reply())
        #expect(throws: BusError.self) { try end.checkReply(end.reply(gpuNS: 1)) }
    }
}
