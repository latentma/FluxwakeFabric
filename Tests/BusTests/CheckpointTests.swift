import CryptoKit
import Foundation
import XCTest
@testable import Fluid

final class CheckpointTests: XCTestCase {
    private let size = 48
    private let step: UInt64 = 0xfedcba98_76543210
    private let ball = SIMD3<Float>(0, 0.5, 1)

    private func withPath(_ body: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try body(folder.appendingPathComponent("field.ffw"))
    }

    private func payload() -> Data {
        var bytes = Data(count: 48 * 48 * 72 * 16)
        let cell: [Float] = [1, -2, 0.5, -0.0]
        cell.withUnsafeBytes { bytes.replaceSubrange(0..<16, with: $0) }
        bytes[bytes.count - 4] = 1 // The final velocity has the smallest positive subnormal value.
        return bytes
    }

    func testExactLayoutRoundTripAndAtomicReplacement() throws {
        try withPath { url in
            let data = payload()
            try Checkpoint(step: step, ball: ball, data: data).write(url, size: size)
            let raw = try Data(contentsOf: url)
            let header = Data([
                0x46, 0x46, 0x57, 0x31, 48, 0, 0, 0,
                0x10, 0x32, 0x54, 0x76, 0x98, 0xba, 0xdc, 0xfe,
                0, 0, 0, 0, 0, 0, 0, 0x3f,
                0, 0, 0x80, 0x3f, 0, 0, 0, 0
            ])
            XCTAssertEqual(raw.count, 32 + data.count + 32)
            XCTAssertEqual(raw.prefix(32), header)
            XCTAssertTrue(raw.dropFirst(32).dropLast(32) == data)
            XCTAssertEqual(raw.suffix(32), Data(SHA256.hash(data: header + data)))
            let restored = try Checkpoint.read(url, size: size)
            XCTAssertEqual(restored.step, step)
            XCTAssertEqual(restored.ball, ball)
            XCTAssertTrue(restored.data == data)
            try Checkpoint(step: 1, ball: ball, data: data).write(url, size: size)
            XCTAssertEqual(try Checkpoint.read(url, size: size).step, 1)
        }
    }

    func testRejectTamperingTruncationAndTrailingData() throws {
        try withPath { url in
            try Checkpoint(step: step, ball: ball, data: payload()).write(url, size: size)
            let raw = try Data(contentsOf: url)
            for index in [8, 32, raw.count - 33, raw.count - 1] {
                var damaged = raw
                damaged[index] ^= 1
                try damaged.write(to: url)
                XCTAssertThrowsError(try Checkpoint.read(url, size: size))
            }
            try raw.dropLast().write(to: url)
            XCTAssertThrowsError(try Checkpoint.read(url, size: size))
            try (raw + Data([0])).write(to: url)
            XCTAssertThrowsError(try Checkpoint.read(url, size: size))
        }
    }

    func testRejectInvalidContentEvenWithMatchingDigest() throws {
        try withPath { url in
            try Checkpoint(step: step, ball: ball, data: payload()).write(url, size: size)
            let original = try Data(contentsOf: url).dropLast(32)
            let cases: [(Int, UInt32)] = [
                (0, 0), (4, 96), (28, 1), (16, Float.nan.bitPattern),
                (20, Float(-1).bitPattern), (24, Float(2).bitPattern),
                (32, Float.infinity.bitPattern), (original.count - 4, Float.nan.bitPattern)
            ]
            for (offset, value) in cases {
                var body = original
                withUnsafeBytes(of: value.littleEndian) { body.replaceSubrange(offset..<offset+4, with: $0) }
                try (body + Data(SHA256.hash(data: body))).write(to: url)
                XCTAssertThrowsError(try Checkpoint.read(url, size: size), "Offset \(offset)")
            }
        }
    }

    func testFailedWritePreservesExistingFile() throws {
        try withPath { url in
            var data = payload()
            let good = Checkpoint(step: step, ball: ball, data: data)
            try good.write(url, size: size)
            let original = try Data(contentsOf: url)
            for invalid in [-48, 0, 47, 96, 432, Int.max] {
                XCTAssertThrowsError(try good.write(url, size: invalid))
                XCTAssertThrowsError(try Checkpoint.read(url, size: invalid))
            }
            XCTAssertThrowsError(try Checkpoint(step: 2, ball: SIMD3(.nan, 0, 0), data: data).write(url, size: size))
            data[2] = 0x80
            data[3] = 0x7f
            XCTAssertThrowsError(try Checkpoint(step: 2, ball: ball, data: data).write(url, size: size))
            let folder = url.deletingLastPathComponent()
            let badTarget = folder.appendingPathComponent("existing-directory", isDirectory: true)
            try FileManager.default.createDirectory(at: badTarget, withIntermediateDirectories: false)
            XCTAssertThrowsError(try good.write(badTarget, size: size))
            XCTAssertTrue(try Data(contentsOf: url) == original)
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            XCTAssertEqual(Set(names), Set(["field.ffw", "existing-directory"]))
        }
    }

    func testRejectLinkedAndNonregularFiles() throws {
        try withPath { url in
            try Checkpoint(step: step, ball: ball, data: payload()).write(url, size: size)
            let alias = url.appendingPathExtension("link")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: url)
            XCTAssertThrowsError(try Checkpoint.read(alias, size: size))
            XCTAssertThrowsError(try Checkpoint.read(url.deletingLastPathComponent(), size: size))
        }
    }
}
