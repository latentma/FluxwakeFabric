import ClusterMemoryBus
import CryptoKit
import Darwin
import Foundation

/// FFW1 stores the entire grid in global cell order, independent of rank count.
/// Each cell consists of four little-endian FP32 words (p, vx, vy, vz).
struct Checkpoint {
    let step: UInt64
    let ball: SIMD3<Float>
    let data: Data

    private static let magic: UInt32 = 0x31574646
    private static let headerBytes = 32
    private static let digestBytes = 32

    private static func payloadBytes(_ size: Int) throws -> Int {
        guard (48...384).contains(size), size % 48 == 0 else {
            throw BusError("Unsupported checkpoint grid")
        }
        return size * size * (size * 3 / 2) * 16
    }

    private static func validate(_ ball: SIMD3<Float>) throws {
        guard [ball.x, ball.y, ball.z].allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            throw BusError("Invalid checkpoint sphere position")
        }
    }

    private static func validateField(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            for offset in stride(from: 0, to: raw.count, by: 4) {
                let word = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                guard Float(bitPattern: UInt32(littleEndian: word)).isFinite else {
                    throw BusError("Nonfinite checkpoint word at payload byte \(offset)")
                }
            }
        }
    }

    private static func checksum(_ header: Data, _ payload: Data) -> Data {
        var hash = SHA256()
        hash.update(data: header)
        hash.update(data: payload)
        return Data(hash.finalize())
    }

    private static func ioError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    func write(_ url: URL, size: Int) throws {
        let count = try Self.payloadBytes(size)
        guard url.isFileURL, !url.path.utf8.contains(0), data.count == count else {
            throw BusError("Invalid checkpoint destination or payload size")
        }
        try Self.validate(ball)
        try Self.validateField(data)
        let words: [UInt32] = [
            Self.magic, UInt32(size), UInt32(truncatingIfNeeded: step), UInt32(step >> 32),
            ball.x.bitPattern, ball.y.bitPattern, ball.z.bitPattern, 0
        ]
        let header = words.map { $0.littleEndian }.withUnsafeBytes { Data($0) }
        // Stream into a sibling file. Atomic rename keeps a previous checkpoint
        // intact on error and avoids allocating a second full grid for encoding.
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.ioError() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: header)
            try file.write(contentsOf: data)
            try file.write(contentsOf: Self.checksum(header, data))
            try file.synchronize()
            try file.close()
            guard Darwin.rename(temp.path, url.path) == 0 else { throw Self.ioError() }
        } catch {
            try? file.close()
            _ = Darwin.unlink(temp.path)
            throw error
        }
    }

    static func read(_ url: URL, size: Int) throws -> Checkpoint {
        let count = try payloadBytes(size)
        guard url.isFileURL, !url.path.utf8.contains(0) else { throw BusError("Expected a local checkpoint") }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw ioError() }
        defer { _ = Darwin.close(fd) }
        // Validate the open file before allocating. Never size a read from a
        // value supplied by the checkpoint itself.
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ioError() }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size == headerBytes + count + digestBytes else {
            throw BusError("Checkpoint length or file type mismatch")
        }
        func exact(_ n: Int) throws -> Data {
            var bytes = Data(count: n)
            try bytes.withUnsafeMutableBytes { raw in
                var offset = 0
                while offset < n {
                    let amount = Darwin.read(fd, raw.baseAddress! + offset, min(n - offset, 8 << 20))
                    if amount < 0 && errno == EINTR { continue }
                    guard amount >= 0 else { throw ioError() }
                    guard amount > 0 else { throw BusError("Short checkpoint read") }
                    offset += amount
                }
            }
            return bytes
        }
        let header = try exact(headerBytes)
        let words = header.withUnsafeBytes { raw in
            (0..<8).map { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
        guard words[0] == magic, words[1] == UInt32(size), words[7] == 0 else {
            throw BusError("Incompatible checkpoint header")
        }
        let ball = SIMD3(Float(bitPattern: words[4]), Float(bitPattern: words[5]), Float(bitPattern: words[6]))
        try validate(ball)
        let field = try exact(count)
        let expected = try exact(digestBytes)
        var extra: UInt8 = 0
        guard Darwin.read(fd, &extra, 1) == 0, checksum(header, field) == expected else {
            throw BusError("Checkpoint checksum or length mismatch")
        }
        try validateField(field)
        return Checkpoint(step: UInt64(words[2]) | (UInt64(words[3]) << 32), ball: ball, data: field)
    }
}
