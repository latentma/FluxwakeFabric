import Synchronization

/// Assign independent, replayable shards to serial link owners. Network I/O,
/// GPU submission and validation all happen outside this lock. A retired
/// owner cannot return, so each job can have only one accepted completion.
public final class ShardQueue: Sendable {
    public enum Policy: String, Sendable { case fixed, pull }

    private struct Worker: Sendable {
        var next: Int
        var flight: Int?
        var online = true
        var committed = 0
    }

    private struct State: Sendable {
        var workers: [Worker]
        var next = 0
        var completed = 0
        // Each retirement can donate one in-flight job and one stride.
        // All storage scales with link count, independent of payload size.
        var retry: [Int] = []
        var donated: [Int] = []
    }

    private let state: Mutex<State>
    private let jobs: Int
    private let policy: Policy

    public init(jobs: Int, workers: Int, policy: Policy) throws {
        guard (1...100_000).contains(jobs), (1...100_000).contains(workers)
        else { throw BusError("Invalid shard or worker count") }
        self.jobs = jobs
        self.policy = policy
        state = Mutex(State(workers: (0..<workers).map { Worker(next: $0) }))
    }

    /// A nil result can be temporary. Another worker may still hold a job
    /// that must be reassigned on failure. Check outstanding before exiting.
    public func claim(_ worker: Int) throws -> Int? {
        try state.withLock { s in
            guard s.workers.indices.contains(worker), s.workers[worker].online,
                  s.workers[worker].flight == nil
            else { throw BusError("Invalid, retired or busy worker \(worker)") }
            let job: Int
            if let retry = s.retry.popLast() {
                job = retry
            } else if policy == .pull {
                guard s.next < jobs else { return nil }
                job = s.next
                s.next += 1
            } else {
                let lane: Int
                if s.workers[worker].next < jobs { lane = worker }
                else if let donor = s.donated.last { lane = donor }
                else { return nil }
                job = s.workers[lane].next
                let next = job + s.workers.count
                s.workers[lane].next = next
                if lane != worker && next >= jobs { s.donated.removeLast() }
            }
            s.workers[worker].flight = job
            return job
        }
    }

    /// Commit only after checking the result. Reject stale or duplicate replies.
    public func commit(_ worker: Int, job: Int) throws {
        try state.withLock { s in
            guard s.workers.indices.contains(worker), s.workers[worker].online,
                  s.workers[worker].flight == job
            else { throw BusError("Unexpected shard \(job) for worker \(worker)") }
            s.workers[worker].flight = nil
            s.workers[worker].committed += 1
            s.completed += 1
        }
    }

    /// Idempotent even if multiple failure paths report the same link loss.
    public func retire(_ worker: Int) throws {
        try state.withLock { s in
            guard s.workers.indices.contains(worker)
            else { throw BusError("Invalid worker \(worker)") }
            guard s.workers[worker].online else { return }
            s.workers[worker].online = false
            if let job = s.workers[worker].flight {
                s.retry.append(job)
                s.workers[worker].flight = nil
            }
            if policy == .fixed && s.workers[worker].next < jobs {
                s.donated.append(worker)
            }
        }
    }

    public var completed: Int { state.withLock { $0.completed } }
    public var outstanding: Int { jobs - completed }
    public var counts: [Int] { state.withLock { $0.workers.map(\.committed) } }
}
