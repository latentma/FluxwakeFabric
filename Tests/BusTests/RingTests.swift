import Testing
import ClusterMemoryBus

@Test func stalledAndOutOfOrder() throws {
    let r = LatestRing()
    let a = try #require(r.tryReserve(0))
    for _ in 0..<10000 { #expect(r.tryLatest(after: nil) == nil) }
    #expect(r.tryReserve(3) == nil)
    let b = try #require(r.tryReserve(1))
    #expect(r.publish(b))
    #expect(r.publish(a))
    let read = try #require(r.tryLatest(after: nil))
    #expect(read.sequence == 1)
    #expect(r.tryLatest(after: 1) == nil)
    #expect(r.tryReserve(4) == nil)
    #expect(r.release(read))
    #expect(!r.release(read))
    #expect(r.tryReserve(4) != nil)
    #expect(!r.publish(b))
}

@Test func overwriteAndReconnect() throws {
    let r = LatestRing()
    let old = try #require(r.tryReserve(2))
    #expect(r.publish(old))
    let next = try #require(r.tryReserve(5))
    #expect(!r.publish(old))
    #expect(r.publish(next))
    let held = try #require(r.tryLatest(after: nil))
    #expect(held.sequence == 5)
    let fresh = LatestRing()
    let t = try #require(fresh.tryReserve(5))
    #expect(!fresh.publish(held))
    #expect(fresh.publish(t))
    #expect(fresh.tryLatest(after: nil) != nil)
    #expect(!fresh.release(held))
}

@Test func doubleBufferAndFallback() throws {
    let r = LatestRing(doubleBuffered: true)
    let a = try #require(r.tryReserve(0))
    #expect(r.publish(a))
    let t = try #require(r.tryLatest(after: nil))
    let b = try #require(r.tryReserve(1))
    #expect(b.slot == 1)
    #expect(r.tryReserve(2) == nil)
    #expect(r.publish(b))
    #expect(r.release(t))
    #expect(r.tryReserve(2)?.slot == 0)
    var p = Presentation()
    #expect(p.remoteWeight(at: 0) == 0)
    p.accept(4, at: 0)
    #expect(p.remoteWeight(at: 100_000_000) == 1)
    p.accept(3, at: 200_000_000)
    #expect(p.remoteWeight(at: 225_000_000) == 0.5)
    #expect(p.remoteWeight(at: 350_000_000) == 0)
    p.accept(5, at: 400_000_000)
    #expect(p.remoteWeight(at: 400_000_000) == 1)
}
