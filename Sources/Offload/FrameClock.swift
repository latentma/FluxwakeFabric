import Darwin

/// Local simulation of predictable display deadlines. No information from the
/// network or the other machine is used to advance the consumer's clock.
struct FrameClock: Sendable {
    static let period: UInt64 = 1_000_000_000 / 120
    let origin = now()
    let lead: UInt64
    private let numer: UInt64
    private let denom: UInt64

    init(lead: UInt64) {
        precondition(lead < Self.period)
        self.lead = lead
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        numer = UInt64(base.numer)
        denom = UInt64(base.denom)
    }

    func next(after stamp: UInt64, consumer: Bool) -> UInt64 {
        let first = origin + (consumer ? lead : 0)
        guard stamp >= first else { return first }
        return first + ((stamp-first)/Self.period+1)*Self.period
    }

    // This wait drives the terminal timer only. In an engine, supply the
    // predicted presentation deadline and perform one tryLatest in draw.
    func wait(until deadline: UInt64) {
        let current = now()
        if deadline > current {
            let ticks = (deadline-current)*denom/numer
            _ = mach_wait_until(mach_absolute_time()+ticks)
        }
    }
}
