import ClusterMemoryBus
import Darwin
import Foundation

/// Optional, explicit opt-in to a trusted local module. No adapter is loaded by the libraries.
final class JACCL: ShardChannel {
    private typealias Handle = UnsafeMutableRawPointer
    private typealias Text = @convention(c) () -> UnsafePointer<CChar>
    private typealias Open = @convention(c) (Int32, UnsafePointer<CChar>, UnsafePointer<CChar>, Int32) -> Handle?
    private typealias Send = @convention(c) (Handle, UnsafeRawPointer, Int) -> Int32
    private typealias Receive = @convention(c) (Handle, Handle, Int) -> Int32
    private typealias Close = @convention(c) (Handle) -> Void
    static let revision = "dc57a4699930bb992b7add01b652207a27971dea"
    private let handle: Handle
    private let send: Send
    private let receive: Receive
    private let close: Close
    private let lastError: Text
    private let pages: [any PageRegion]
    private let bytes: Int

    init(_ c: Options, _ regions: [any PageRegion]) throws {
        guard let path = c.library, path.contains("/"),
              let image = dlopen(path, RTLD_LOCAL | RTLD_NOW) else {
            throw BusError("Cannot load JACCL. Build the pinned adapter and pass --jaccl-lib with its path.")
        }
        // Keep the image loaded until process exit. JACCL may own thread-local destructors.
        func symbol<F>(_ name: String, _ type: F.Type) throws -> F {
            guard let p = dlsym(image, "ff_jaccl_" + name) else { throw BusError("Missing JACCL ABI symbol \(name)") }
            return unsafeBitCast(p, to: type)
        }
        let revision = try symbol("revision", Text.self)
        guard String(cString: revision()) == Self.revision else { throw BusError("Wrong JACCL revision") }
        let open = try symbol("open", Open.self)
        let err = try symbol("error", Text.self)
        lastError = err
        close = try symbol("close", Close.self)
        send = try symbol("send", Send.self)
        receive = try symbol("recv", Receive.self)
        let listener = c.master != c.reverse
        let coordinator = listener ? c.local : c.host
        guard let h = c.local.withCString({ device in
            coordinator.withCString { open(listener ? 0 : 1, device, $0, Int32(c.port)) }
        }) else { throw BusError(String(cString: err())) }
        handle = h
        pages = regions
        bytes = c.bytes
        // Verify the shape in a fixed-size exchange before touching the data buffers.
        let fields: [UInt64] = [0x434d4231, UInt64(c.bytes), UInt64(c.warmup), UInt64(c.rounds),
                                 c.affine ? 1 : 0, c.master ? 1 : 0]
        var expected = fields
        expected[5] ^= 1
        var peer = Array(repeating: UInt64(0), count: fields.count)
        for tx in [listener, !listener] {
            let rc = tx ? fields.withUnsafeBytes { send(h, $0.baseAddress!, $0.count) }
                        : peer.withUnsafeMutableBytes { receive(h, $0.baseAddress!, $0.count) }
            guard rc == 0 else { throw BusError(String(cString: err())) }
        }
        guard peer == expected else { throw BusError("JACCL benchmark option mismatch") }
    }

    deinit { close(handle) }

    func transfer(pool: Int, offset: Int, phase: UInt32, sending: Bool) throws -> Double {
        guard pages.indices.contains(pool), offset >= 0, offset <= pages[pool].capacity - bytes
        else { throw BusError("Invalid JACCL buffer") }
        let p = pages[pool].address.advanced(by: offset)
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let rc = sending ? send(handle, p, bytes) : receive(handle, p, bytes)
        guard rc == 0 else { throw BusError(String(cString: lastError())) }
        return Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6
    }
}
