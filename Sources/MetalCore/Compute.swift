import Foundation
import Metal

public enum ComputeError: Error { case allocation, pipeline, encoding, execution }

public final class SharedPages {
    public let buffer: MTLBuffer
    public var address: UnsafeMutableRawPointer { buffer.contents() }
    public var capacity: Int { buffer.length }

    public init(device: MTLDevice, length: Int) throws {
        let page = Int(getpagesize())
        guard length > 0, length <= device.maxBufferLength, length <= Int.max - page else {
            throw ComputeError.allocation
        }
        let n = (length + page - 1) / page * page
        guard n <= device.maxBufferLength,
              let shared = device.makeBuffer(length: n, options: .storageModeShared),
              Int(bitPattern: shared.contents()) % page == 0 else {
            throw ComputeError.allocation
        }
        buffer = shared
    }
}

// No staging buffers. Master has two independently leasable result slots.
public final class SharedPool {
    public let input: SharedPages
    public let outputs: [SharedPages]
    public init(device: MTLDevice, length: Int, doubleBuffered: Bool) throws {
        input = try SharedPages(device: device, length: length)
        outputs = try (0..<(doubleBuffered ? 2 : 1)).map { _ in
            try SharedPages(device: device, length: length)
        }
    }
}

public protocol ShardCompute {
    func submit(_ input: MTLBuffer, _ output: MTLBuffer, offset: Int, bytes: Int,
                completion: @escaping @Sendable (Result<Double, ComputeError>) -> Void) throws
}

public final class Affine: ShardCompute {
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState

    public init(device: MTLDevice) throws {
        guard let url = Bundle.module.url(forResource: "Affine", withExtension: "metal"),
              let q = device.makeCommandQueue() else { throw ComputeError.pipeline }
        let source = try String(contentsOf: url, encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        guard let function = library.makeFunction(name: "affine") else { throw ComputeError.pipeline }
        queue = q
        pipeline = try device.makeComputePipelineState(function: function)
    }

    public func submit(_ input: MTLBuffer, _ output: MTLBuffer, offset: Int, bytes: Int,
                       completion: @escaping @Sendable (Result<Double, ComputeError>) -> Void) throws {
        guard offset >= 0, offset % 4 == 0, bytes > 0, bytes/4 <= UInt32.max,
              bytes <= min(input.length,output.length)-offset,
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { throw ComputeError.encoding }
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(input, offset: offset, index: 0)
        encoder.setBuffer(output, offset: offset, index: 1)
        var shape = SIMD2<UInt32>(UInt32(bytes/4), UInt32(bytes%4))
        encoder.setBytes(&shape, length: MemoryLayout.size(ofValue: shape), index: 2)
        encoder.dispatchThreads(MTLSize(width: max(1,bytes/4), height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: min(256,pipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
        encoder.endEncoding()
        command.addCompletedHandler { cb in
            guard cb.status == .completed else { completion(.failure(.execution)); return }
            let elapsed = (cb.gpuEndTime - cb.gpuStartTime) * 1e6
            completion(.success(cb.gpuStartTime > 0 && elapsed > 0 ? elapsed : .nan))
        }
        command.commit()
    }
}
