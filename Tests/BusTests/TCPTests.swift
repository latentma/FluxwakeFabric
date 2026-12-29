import ClusterMemoryBus
import Darwin
import Dispatch
import XCTest

// Plain heap storage keeps this suite independent of Metal hardware and RDMA.
private final class TCPTestBuffer: PageRegion {
    let address: UnsafeMutableRawPointer
    let capacity: Int

    init(_ size: Int) {
        capacity = size
        address = .allocate(byteCount: size, alignment: 16)
        memset(address, 0xa5, size)
    }

    deinit { address.deallocate() }
}

private func loopbackPort() throws -> UInt16 {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw BusError("Cannot allocate test socket") }
    defer { _ = Darwin.close(fd) }
    var address = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_len = UInt8(length)
    address.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
    let result = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw -> Int32 in
            guard Darwin.bind(fd, raw, length) == 0 else { return -1 }
            return Darwin.getsockname(fd, raw, &length)
        }
    }
    guard result == 0 else { throw BusError("Cannot reserve loopback test port") }
    return UInt16(bigEndian: address.sin_port)
}

private func pair(_ run: @escaping @Sendable (Bool, UInt16) throws -> Void) throws {
    let port = try loopbackPort()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        defer { done.signal() }
        do { try run(false, port) } catch { XCTFail("Worker: \(error)") }
    }
    defer { XCTAssertEqual(done.wait(timeout: .now() + 10), .success) }
    try run(true, port)
}

private func channel(master: Bool, port: UInt16, buffer: TCPTestBuffer, bytes: Int = 16,
                     reverse: Bool = false, rounds: UInt32 = 2, timeoutMS: UInt32 = 4_000) throws -> TCPChannel {
    try TCPChannel(master: master, reverse: reverse, host: "127.0.0.1", local: "127.0.0.1",
                   port: port, bytes: bytes, rounds: rounds, timeoutMS: timeoutMS, regions: [buffer])
}

final class TCPTests: XCTestCase {
    func testExactSliceLengthsOnOneStream() throws {
        try pair { master, port in
            let buffer = TCPTestBuffer(96)
            let link = try channel(master: master, port: port, buffer: buffer, bytes: 64)
            for (i, size) in [1,63,64,29].enumerated() {
                let send = master == (i % 2 == 0)
                memset(buffer.address, 0xa5, 96)
                if send { memset(buffer.address+11, 0x38, size) }
                _ = try link.slice(pool: 0, offset: 11, length: size, phase: UInt32(i), sending: send)
                let p = buffer.address.assumingMemoryBound(to: UInt8.self)
                XCTAssertEqual(p[10], 0xa5)
                XCTAssertEqual(p[11+size-1], 0x38)
                XCTAssertEqual(p[11+size], 0xa5)
            }
            XCTAssertThrowsError(try link.slice(pool: 0, length: 65, phase: 4, sending: master))
        }
    }

    func testRoundTripAndReverseWithOddTail() throws {
        for reverse in [false, true] {
            try pair { master, port in
                let n = (4 << 20) + 3
                let buffer = TCPTestBuffer(n + 32)
                let bus = try channel(master: master, port: port, buffer: buffer, bytes: n, reverse: reverse)
                let offset = master ? 5 : 17
                let p = buffer.address + offset
                XCTAssertThrowsError(try bus.transfer(pool: 1, phase: 0, sending: master))
                XCTAssertThrowsError(try bus.transfer(pool: 0, offset: -1, phase: 0, sending: master))
                XCTAssertThrowsError(try bus.transfer(pool: 0, offset: 33, phase: 0, sending: master))
                for i in 0..<4 {
                    let sending = master == i.isMultiple(of: 2)
                    let expected = TCPTestBuffer(n)
                    memset(expected.address, Int32(i + 1), n)
                    if sending { memcpy(p, expected.address, n) }
                    let elapsed = try bus.transfer(pool: 0, offset: offset, phase: UInt32(i % 2), sending: sending)
                    XCTAssertGreaterThan(elapsed, 0)
                    XCTAssertEqual(memcmp(p, expected.address, n), 0)
                    XCTAssertEqual((p - 1).load(as: UInt8.self), 0xa5)
                    XCTAssertEqual((p + n).load(as: UInt8.self), 0xa5)
                }
            }
        }
    }

    func testHandshakeRejectsInconsistentLengthAndRounds() throws {
        for wrongLength in [false, true] {
            try pair { master, port in
                XCTAssertThrowsError(try channel(master: master, port: port, buffer: TCPTestBuffer(32),
                                                  bytes: wrongLength && master ? 17 : 16,
                                                  rounds: !wrongLength && master ? 3 : 2)) { error in
                    XCTAssertTrue(String(describing: error).contains("frame mismatch"))
                }
            }
        }
    }

    func testMismatchedPhaseOrDirectionRetiresConnectionBeforePayload() throws {
        for wrongPhase in [false, true] {
            try pair { master, port in
                let buffer = TCPTestBuffer(16)
                let bus = try channel(master: master, port: port, buffer: buffer)
                let sending = wrongPhase ? master : true
                let phase: UInt32 = wrongPhase && master ? 1 : 0
                if master { memset(buffer.address, 0, 16) }
                XCTAssertThrowsError(try bus.transfer(pool: 0, phase: phase, sending: sending)) { error in
                    XCTAssertTrue(String(describing: error).contains("frame mismatch"))
                }
                XCTAssertThrowsError(try bus.transfer(pool: 0, phase: 1, sending: master)) { error in
                    XCTAssertTrue(String(describing: error).contains("Retired"))
                }
                if !master { XCTAssertEqual(buffer.address.load(as: UInt8.self), 0xa5) }
            }
        }
    }

    func testListenerDeadline() throws {
        let port = try loopbackPort()
        XCTAssertThrowsError(try channel(master: true, port: port, buffer: TCPTestBuffer(16), timeoutMS: 40)) {
            XCTAssertEqual(($0 as? BusError)?.retryable, true)
        }
    }

    func testTransferDeadlineAndDisconnect() throws {
        let unblock = DispatchSemaphore(value: 0)
        try pair { master, port in
            let bus = try channel(master: master, port: port, buffer: TCPTestBuffer(16), timeoutMS: 800)
            if master {
                defer { unblock.signal() }
                XCTAssertThrowsError(try bus.transfer(pool: 0, phase: 0, sending: true)) {
                    XCTAssertTrue(String(describing: $0).contains("deadline"))
                }
            } else {
                XCTAssertEqual(unblock.wait(timeout: .now() + 5), .success)
                XCTAssertThrowsError(try bus.transfer(pool: 0, phase: 0, sending: false)) {
                    XCTAssertEqual(($0 as? BusError)?.retryable, true)
                }
            }
        }
    }

    func testRejectInvalidInputBeforeBinding() {
        for invalid in ["0.0.0.0", "127.0.0.1\0suffix", "hostname"] {
            XCTAssertThrowsError(try TCPChannel(master: true, reverse: false, host: "", local: invalid,
                                                port: 9000, bytes: 8, rounds: 1, timeoutMS: 1_000,
                                                regions: [TCPTestBuffer(8)])) { error in
                XCTAssertTrue(String(describing: error).contains("IPv4"))
            }
        }
        XCTAssertThrowsError(try channel(master: false, port: 9000, buffer: TCPTestBuffer(8), bytes: 9))
    }
}
