import ClusterMemoryBus
import Darwin
import Testing

private final class Pages: PageRegion {
    let capacity = 3 * ThunderboltChannel.chunk
    let address: UnsafeMutableRawPointer
    init() { address = .allocate(byteCount: capacity, alignment: Int(getpagesize())) }
    deinit { address.deallocate() }
}

private final class MockStaging: StagingPool {
    let slots: [any PageRegion]
    init(_ pages: [Pages]) { slots = pages }
    func enqueue(slot: Int, matrix: any PageRegion, offset: Int, length: Int, sending: Bool) throws {}
    func wait(slot: Int) throws {}
}

@Test func overlapRejectedBeforeVerbsSetup() throws {
    let a = Pages(), b = Pages()
    for slabs in [[a, b], [b, b]] {
        do {
            _ = try ThunderboltChannel(master: false, reverse: false, host: "invalid", local: "",
                                       port: 9000, bytes: 4, rounds: 1, timeoutMS: 100,
                                       regions: [a], staging: MockStaging(slabs))
            Issue.record("The channel accepted overlapping allocations")
        } catch let error as BusError {
            #expect(error.description == "Pool overlap")
        }
    }
}
