import ClusterMemoryBus
import Testing

@Test func shardBoundsAndOwnership() throws {
    for invalid in [-1, 0, 100_001, Int.max] {
        #expect(throws: BusError.self) { try ShardQueue(jobs: invalid, workers: 1, policy: .pull) }
        #expect(throws: BusError.self) { try ShardQueue(jobs: 1, workers: invalid, policy: .fixed) }
    }
    let queue = try ShardQueue(jobs: 2, workers: 3, policy: .fixed)
    for invalid in [-1, 3, Int.max] {
        #expect(throws: BusError.self) { try queue.claim(invalid) }
        #expect(throws: BusError.self) { try queue.commit(invalid, job: 0) }
        #expect(throws: BusError.self) { try queue.retire(invalid) }
    }
    #expect(try queue.claim(1) == 1)
    #expect(try queue.claim(0) == 0)
    #expect(try queue.claim(2) == nil)
    #expect(queue.outstanding == 2)
    #expect(throws: BusError.self) { try queue.claim(1) }
    #expect(throws: BusError.self) { try queue.commit(0, job: 1) }
    #expect(throws: BusError.self) { try queue.commit(2, job: 1) }
    #expect(throws: BusError.self) { try queue.commit(1, job: -1) }
    #expect(throws: BusError.self) { try queue.commit(1, job: 2) }
    try queue.commit(0, job: 0)
    #expect(throws: BusError.self) { try queue.commit(0, job: 0) }
    #expect(queue.completed == 1)
    #expect(queue.outstanding == 1)
    try queue.commit(1, job: 1)
    #expect(queue.counts == [1, 1, 0])
    #expect(queue.outstanding == 0)
}

@Test func pullRewardsFreeLinkAndReclaimsFinalFlight() throws {
    let queue = try ShardQueue(jobs: 10, workers: 2, policy: .pull)
    #expect(try queue.claim(1) == 0)
    for job in 1...9 {
        #expect(try queue.claim(0) == job)
        try queue.commit(0, job: job)
    }
    #expect(try queue.claim(0) == nil)
    #expect(queue.outstanding == 1)
    try queue.retire(1)
    try queue.retire(1)
    #expect(try queue.claim(0) == 0)
    #expect(throws: BusError.self) { try queue.commit(1, job: 0) }
    #expect(throws: BusError.self) { try queue.claim(1) }
    try queue.commit(0, job: 0)
    #expect(try queue.claim(0) == nil)
    #expect(queue.counts == [10, 0])
}

@Test func fixedSurvivesLossOfReplacementOwner() throws {
    let queue = try ShardQueue(jobs: 11, workers: 3, policy: .fixed)
    for worker in 0..<3 {
        #expect(try queue.claim(worker) == worker)
        try queue.commit(worker, job: worker)
    }
    #expect(try queue.claim(1) == 4)
    #expect(try queue.claim(2) == 5)
    try queue.retire(1)
    #expect(try queue.claim(0) == 4)
    try queue.retire(0)
    try queue.commit(2, job: 5)
    var reassigned = [Int]()
    while let job = try queue.claim(2) {
        reassigned.append(job)
        try queue.commit(2, job: job)
    }
    #expect(reassigned.sorted() == [3, 4, 6, 7, 8, 9, 10])
    #expect(queue.counts == [1, 1, 9])
    #expect(queue.outstanding == 0)
}

@Test(arguments: [ShardQueue.Policy.fixed, .pull])
func shardQueueConcurrentOwners(_ policy: ShardQueue.Policy) async throws {
    let total = 100_000
    let queue = try ShardQueue(jobs: total, workers: 2, policy: policy)
    let ids = try await withThrowingTaskGroup(of: [Int].self) { group in
        for worker in 0..<2 {
            group.addTask {
                var accepted = [Int]()
                while let job = try queue.claim(worker) {
                    if policy == .fixed && job % 2 != worker { throw BusError("Wrong fixed owner") }
                    try queue.commit(worker, job: job)
                    accepted.append(job)
                }
                return accepted
            }
        }
        var all = [Int]()
        for try await batch in group { all.append(contentsOf: batch) }
        return all
    }
    #expect(ids.sorted().elementsEqual(0..<total))
    #expect(queue.outstanding == 0)
    #expect(queue.completed == total)
    #expect(queue.counts.reduce(0, +) == total)
    if policy == .fixed { #expect(queue.counts == [50_000, 50_000]) }
}
