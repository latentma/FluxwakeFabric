import Darwin

/// A fixed-size, two-peer TCP stream for a trusted network. Each endpoint owns
/// its buffers and runs all operations serially on a dedicated network thread.
/// No Metal device, verbs device or page alignment is needed for plain memory.
public final class TCPChannel: ShardChannel {
    public let bytes: Int
    private let stream: TCPStream
    private let owners: [any PageRegion]
    private let timeoutNS: UInt64
    private var sequence: UInt64 = 0
    private var failed = false

    /// Supply IPv4 literals. The master listens unless both peers set reverse.
    /// Empty local means loopback for a listener and automatic routing for a
    /// dialer. A listener checks the peer's source IP if host is supplied.
    /// timeoutMS bounds connection setup and each complete transfer separately.
    public init(master: Bool, reverse: Bool, host: String, local: String, port: UInt16,
                bytes: Int, rounds: UInt32, timeoutMS: UInt32, regions: [any PageRegion]) throws {
        guard port != 0, bytes > 0, rounds > 0, timeoutMS > 0,
              (1...4).contains(regions.count), regions.allSatisfy({ $0.capacity >= bytes })
        else { throw BusError("Invalid TCP endpoint or buffer size") }

        self.bytes = bytes
        owners = regions
        timeoutNS = UInt64(timeoutMS) * 1_000_000
        let deadline = tcpNow() + timeoutNS
        stream = try TCPStream.open(listening: master != reverse, host: host,
                                    local: local, port: port, deadline: deadline)
        // FFB1. All control words are big endian. Pool indices and offsets
        // are local choices, so the peers can have different buffer layouts.
        try stream.confirm(kind: 0x4646_4231, flag: master, value: rounds,
                           sequence: 0, bytes: bytes, deadline: deadline)
    }

    /// Returns milliseconds from BEGIN through peer DRAIN, including waits.
    /// The caller must finish local GPU writes before sending and finish all
    /// previous readers before receiving. On error discard the partial result.
    public func transfer(pool: Int, offset: Int = 0, phase: UInt32, sending: Bool) throws -> Double {
        try slice(pool:pool, offset:offset, length:bytes, phase:phase, sending:sending)
    }

    /// Negotiate the exact length on both peers. A mismatch retires this channel.
    public func slice(pool: Int, offset: Int = 0, length: Int, phase: UInt32, sending: Bool) throws -> Double {
        let bytes = length
        guard length > 0 && length <= self.bytes else { throw BusError("Invalid TCP slice length") }
        guard !failed else { throw BusError("Retired TCP session") }
        guard owners.indices.contains(pool), offset >= 0, offset <= owners[pool].capacity - bytes
        else { throw BusError("Invalid TCP region") }
        let start = tcpNow()
        let deadline = start + timeoutNS
        do {
            guard sequence != UInt64.max else { throw BusError("TCP sequence exhausted") }
            sequence += 1
            try stream.confirm(kind: 0x4245_474e, flag: sending, value: phase,
                               sequence: sequence, bytes: bytes, deadline: deadline)
            try stream.move(owners[pool].address + offset, length: bytes,
                            sending: sending, deadline: deadline)
            try stream.confirm(kind: 0x4452_414e, flag: sending, value: phase,
                               sequence: sequence, bytes: bytes, deadline: deadline)
            return Double(tcpNow() - start) / 1_000_000
        } catch {
            failed = true
            _ = Darwin.shutdown(stream.fd, SHUT_RDWR)
            throw error
        }
    }
}

private func tcpNow() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

private func socketFailure(_ operation: String, _ code: Int32 = errno) -> BusError {
    let transient = [ECONNRESET, EPIPE, ETIMEDOUT, ECONNABORTED, ECONNREFUSED,
                     EHOSTUNREACH, ENETUNREACH, ENETDOWN].contains(code)
    return BusError("TCP \(operation) (\(code)): \(String(cString: strerror(code)))", retryable: transient)
}

private func remaining(_ deadline: UInt64) throws -> UInt64 {
    let now = tcpNow()
    guard now < deadline else { throw socketFailure("deadline", ETIMEDOUT) }
    return deadline - now
}

private func endpoint(_ ip: String, port: UInt16) throws -> sockaddr_in {
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_port = port.bigEndian
    guard !ip.utf8.contains(0), inet_pton(AF_INET, ip, &address.sin_addr) == 1,
          address.sin_addr.s_addr != 0 else { throw BusError("Expected a nonzero IPv4 literal") }
    return address
}

private func withAddress<T>(_ address: inout sockaddr_in,
                            _ body: (UnsafeMutablePointer<sockaddr>) -> T) -> T {
    withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, body) }
}

private final class TCPStream {
    let fd: Int32

    private init(_ descriptor: Int32) throws {
        guard descriptor >= 0 else { throw socketFailure("socket") }
        fd = descriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { throw socketFailure("fcntl") }
        try enable(SO_NOSIGPIPE)
        try enable(TCP_NODELAY, level: IPPROTO_TCP)
    }

    deinit { _ = Darwin.close(fd) }

    private func enable(_ option: Int32, level: Int32 = SOL_SOCKET) throws {
        var one: Int32 = 1
        guard setsockopt(fd, level, option, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
        else { throw socketFailure("setsockopt") }
    }

    // The same absolute deadline covers all partial I/O and interrupted waits.
    private func wait(writing: Bool, deadline: UInt64) throws {
        var event = pollfd(fd: fd, events: Int16(writing ? POLLOUT : POLLIN), revents: 0)
        while true {
            let ms = (try remaining(deadline) + 999_999) / 1_000_000
            let result = Darwin.poll(&event, 1, Int32(clamping: ms))
            // Retry the syscall even for hangup, so a buffered tail can drain.
            if result > 0 { return }
            if result < 0 && errno != EINTR { throw socketFailure("poll") }
        }
    }

    static func open(listening: Bool, host: String, local: String, port: UInt16,
                     deadline: UInt64) throws -> TCPStream {
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bindIP = listening && local.isEmpty ? "127.0.0.1" : local
        var peer = try listening && host.isEmpty ? sockaddr_in() : endpoint(host, port: port)
        while true {
            _ = try remaining(deadline)
            let socket = try TCPStream(Darwin.socket(AF_INET, SOCK_STREAM, 0))
            let fd = socket.fd
            if listening { try socket.enable(SO_REUSEADDR) }
            if !bindIP.isEmpty {
                var address = try endpoint(bindIP, port: listening ? port : 0)
                guard withAddress(&address, { Darwin.bind(fd, $0, size) }) == 0
                else { throw socketFailure("bind") }
            }
            if listening {
                guard Darwin.listen(fd, 1) == 0 else { throw socketFailure("listen") }
                while true {
                    try socket.wait(writing: false, deadline: deadline)
                    var source = sockaddr_in()
                    var length = size
                    let client = withAddress(&source) { Darwin.accept(fd, $0, &length) }
                    if client < 0 {
                        if errno == EINTR || errno == EAGAIN { continue }
                        throw socketFailure("accept")
                    }
                    let accepted = try TCPStream(client)
                    guard host.isEmpty || peer.sin_addr.s_addr == source.sin_addr.s_addr
                    else { throw BusError("Unexpected TCP peer") }
                    return accepted
                }
            }
            if withAddress(&peer, { Darwin.connect(fd, $0, size) }) == 0 { return socket }
            var code = errno
            if code == EINPROGRESS || code == EINTR {
                try socket.wait(writing: true, deadline: deadline)
                var length = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &length) == 0
                else { throw socketFailure("connect status") }
                if code == 0 { return socket }
            }
            // Permit either peer to start first. A failed connect needs a new socket.
            guard code == ECONNREFUSED else { throw socketFailure("connect", code) }
            usleep(useconds_t(min(25_000, try remaining(deadline) / 1_000)))
        }
    }

    func confirm(kind: UInt32, flag: Bool, value: UInt32,
                 sequence: UInt64, bytes: Int, deadline: UInt64) throws {
        var outgoing = [kind, flag ? 1 : 0, value, UInt32(sequence >> 32),
                        UInt32(truncatingIfNeeded: sequence), UInt32(bytes >> 32),
                        UInt32(truncatingIfNeeded: bytes)].map { $0.bigEndian }
        var incoming = [UInt32](repeating: 0, count: outgoing.count)
        try outgoing.withUnsafeMutableBytes {
            try move($0.baseAddress!, length: $0.count, sending: true, deadline: deadline)
        }
        try incoming.withUnsafeMutableBytes {
            try move($0.baseAddress!, length: $0.count, sending: false, deadline: deadline)
        }
        outgoing[1] = (flag ? UInt32(0) : 1).bigEndian
        guard incoming == outgoing else { throw BusError("TCP frame mismatch at sequence \(sequence)") }
    }

    func move(_ address: UnsafeMutableRawPointer, length: Int, sending: Bool, deadline: UInt64) throws {
        var offset = 0
        while offset < length {
            _ = try remaining(deadline)
            // Bound each syscall, including when the negotiated payload exceeds INT_MAX.
            let count = min(length - offset, 4 << 20)
            let n = sending ? Darwin.send(fd, address + offset, count, 0)
                            : Darwin.recv(fd, address + offset, count, 0)
            if n > 0 {
                offset += n
            } else if n == 0 {
                throw socketFailure("peer closed", ECONNRESET)
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                try wait(writing: sending, deadline: deadline)
            } else if errno != EINTR {
                throw socketFailure(sending ? "send" : "recv")
            }
        }
    }
}
