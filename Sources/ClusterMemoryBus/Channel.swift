import CVerbsBridge
import Darwin

public struct BusError: Error, CustomStringConvertible, Sendable {
    public let description: String
    public let retryable: Bool
    public init(_ message: String, retryable: Bool = false) {
        description = message
        self.retryable = retryable
    }
}

/// Keep address and capacity stable for the entire channel lifetime.
public protocol PageRegion: AnyObject {
    var address: UnsafeMutableRawPointer { get }
    var capacity: Int { get }
}

/// The two slot objects and their addresses must remain stable for the entire session.
public protocol StagingPool: AnyObject {
    var slots: [any PageRegion] { get }
    func enqueue(slot: Int, matrix: any PageRegion, offset: Int, length: Int, sending: Bool) throws
    func wait(slot: Int) throws
}

/// Calls block on the owner thread. A successful transfer returns elapsed milliseconds.
public protocol ShardChannel: AnyObject {
    func transfer(pool: Int, offset: Int, phase: UInt32, sending: Bool) throws -> Double
}

// One serial network thread owns a channel. No API in this class runs on draw.
public final class ThunderboltChannel: ShardChannel {
    public static let chunk = Int(BUS_CHUNK)
    public let bytes: Int
    private let handle: OpaquePointer
    private let owners: [any PageRegion]
    private let staging: (any StagingPool)?
    private let registered: [any PageRegion]
    private var failed = false

    public init(master: Bool, reverse: Bool, host: String, local: String, port: UInt16,
                bytes: Int, rounds: UInt32, timeoutMS: UInt32, regions: [any PageRegion], staging: (any StagingPool)? = nil) throws {
        let page = Int(getpagesize())
        guard bytes > 0, rounds > 0, port > 0, timeoutMS > 0, (1...4).contains(regions.count),
              !host.utf8.contains(0), !local.utf8.contains(0)
        else { throw BusError("Invalid shape or endpoint") }
        let slabs = staging?.slots ?? []
        let allocations = regions + slabs
        for (i,r) in allocations.enumerated() {
            guard r.capacity > 0, r.capacity % page == 0, Int(bitPattern:r.address) % page == 0
            else { throw BusError("Expected stable page-aligned shared Metal storage") }
            for other in allocations.prefix(i) {
                let a = UInt(bitPattern: r.address), b = UInt(bitPattern: other.address)
                let overlaps = a >= b ? a - b < UInt(other.capacity) : b - a < UInt(r.capacity)
                if overlaps { throw BusError("Pool overlap") }
            }
        }
        self.staging = staging
        if staging != nil {
            guard slabs.count == 2, slabs.allSatisfy({ $0.capacity >= 3*Self.chunk })
            else { throw BusError("Expected two 12 MiB registered slabs") }
        }
        self.bytes = bytes
        owners = regions
        registered = staging == nil ? regions : slabs
        guard let h = bus_open(master ? 1 : 0, reverse ? 1 : 0, host, local, port,
                               UInt64(bytes), rounds, timeoutMS, staging == nil ? 0 : 1) else {
            throw BusError("UC handshake failed. Check peer IPv4 GIDs, TCP listener and dimensions.")
        }
        handle = h
        if staging != nil {
            // Invoked synchronously only inside bus_transfer, on this channel's owner thread.
            bus_bind_copy(h, Unmanaged.passUnretained(self).toOpaque()) { raw, wait, p, slot, offset, n, tx in
                guard let raw else { return EINVAL }
                let channel = Unmanaged<ThunderboltChannel>.fromOpaque(raw).takeUnretainedValue()
                guard let pool = channel.staging, channel.owners.indices.contains(Int(p)) else { return EINVAL }
                do {
                    if wait != 0 { try pool.wait(slot: Int(slot)) }
                    else {
                        try pool.enqueue(slot: Int(slot), matrix: channel.owners[Int(p)],
                                         offset: offset, length: n, sending: tx != 0)
                    }
                    return 0
                } catch {
                    print("Staging failed:", error)
                    return EIO
                }
            }
        }
        for (i, region) in registered.enumerated() {
            try check(bus_register(h, UInt32(i), region.address, region.capacity), "Register pool \(i)")
        }
    }

    deinit {
        if bus_close(handle) != 0 {
            // Exceptional driver teardown: never recycle the DMA mappings.
            for owner in registered { _ = Unmanaged.passRetained(owner as AnyObject) }
            print("Quarantined registered buffers until exit")
        }
    }

    public func enableBatchTrace() throws {
        guard !failed else { throw BusError("Retired session") }
        try check(bus_enable_trace(handle), "Enable batch timing")
    }

    /// Local software intervals only. TX starts before the first payload SEND,
    /// RX before granting credit. Both end after checking the last WC.
    public func batchTrace(sending: Bool) -> [(start: UInt64, end: UInt64)] {
        var count: UInt32 = 0
        guard let p = bus_intervals(handle, sending ? 1 : 0, &count) else { return [] }
        return (0..<Int(count)).map { (p[$0].start_ns, p[$0].end_ns) }
    }

    public func transfer(pool: Int, offset: Int = 0, phase: UInt32, sending: Bool) throws -> Double {
        guard !failed, owners.indices.contains(pool), offset >= 0, (staging != nil || offset == 0), offset <= owners[pool].capacity - bytes
        else { throw BusError("Invalid region or failed session") }
        var elapsed = 0.0
        try check(bus_transfer(handle, UInt32(pool), offset, phase, sending ? 1 : 0, &elapsed),
                  "Transfer phase=\(phase)")
        return elapsed
    }

    /// Offset is local. A sender may transmit a subrange of the resident matrix
    /// into a compact result region on its peer. Direct MRs allow prefixes only.
    public func slice(pool: Int, offset: Int = 0, length: Int, phase: UInt32, sending: Bool) throws -> Double {
        guard !failed, (staging != nil || offset == 0), owners.indices.contains(pool), length > 0, length <= bytes,
              offset >= 0, offset <= bytes - length, offset <= owners[pool].capacity - length
        else { throw BusError("Invalid slice or failed session") }
        var duration = 0.0
        try check(bus_slice(handle, UInt32(pool), offset, length, phase, sending ? 1 : 0, &duration),
                  "Slice phase=\(phase)")
        return duration
    }

    /// Direct access to one registered slab, for use by an exclusive lease
    /// holder. Do not overlap a display/GPU lease with a staged transfer.
    public func slot(_ index: Int, length: Int, phase: UInt32, sending: Bool) throws -> Double {
        guard !failed, let staging, (0...1).contains(index),
              (1...min(Self.chunk, bytes)).contains(length) else { throw BusError("Invalid direct slot") }
        do { try staging.wait(slot: index) }
        catch { failed = true; throw error }
        var duration = 0.0
        try check(bus_slot(handle, UInt32(index), length, phase, sending ? 1 : 0, &duration),
                  "Slot phase=\(phase)")
        return duration
    }

    public func send(_ command: ResidentCommand) throws { try sendRecord(command.words) }
    public func sendTile(_ command: TileCommand) throws { try sendRecord(command.words) }
    public func receive() throws -> ResidentCommand { try decode(ResidentCommand.init(words:)) }
    public func receiveTile() throws -> TileCommand { try decode(TileCommand.init(words:)) }

    func sendRecord(_ body: [UInt32]) throws {
        guard !failed else { throw BusError("Retired session") }
        var words = body
        precondition(words.count == Int(BUS_RECORD_WORDS))
        try check(bus_record(handle, &words, 1), "Send control")
    }

    func decode<T>(_ parse: ([UInt32]) throws -> T) throws -> T {
        guard !failed else { throw BusError("Retired session") }
        var words = [UInt32](repeating: 0, count: Int(BUS_RECORD_WORDS))
        try check(bus_record(handle, &words, 0), "Receive control")
        do { return try parse(words) }
        catch { failed = true; throw error }
    }

    public func exchangeTimings(gpuUS: inout Double, returnMS: inout Double, dispatchMS: inout Double) throws {
        guard !failed else { throw BusError("Failed session") }
        try check(bus_timings(handle, &gpuUS, &returnMS, &dispatchMS), "Round ACK")
    }

    private func check(_ code: Int32, _ operation: String) throws {
        guard code == 0 else {
            failed = true
            let lost = [ECONNRESET, EPIPE, ETIMEDOUT, EAGAIN, ENOTCONN, ECONNABORTED, ENETDOWN].contains(code)
            throw BusError("\(operation) failed (\(code)): \(String(cString: strerror(code)))", retryable: lost)
        }
    }
}
