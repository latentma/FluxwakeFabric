import Foundation
import Metal

/// The worker retains this state for the lifetime of one connection.
/// Only the owner of the channel waits for the local completion callback.
public final class ResidentCompute {
    public let state, patch: SharedPages
    private let sample: SharedPages
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let elements, patchCapacity: Int

    public init(device: MTLDevice, elements: Int, patchCapacity: Int,
                mappedPatch: SharedPages? = nil, mappedView: SharedPages? = nil) throws {
        guard elements > 0, elements <= UInt32.max, (1...elements).contains(patchCapacity),
              let url = Bundle.module.url(forResource: "Resident", withExtension: "metal"),
              let q = device.makeCommandQueue() else { throw ComputeError.pipeline }
        let lib = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
        guard let f = lib.makeFunction(name: "accumulate") else { throw ComputeError.pipeline }
        queue = q
        pipeline = try device.makeComputePipelineState(function: f)
        self.elements = elements
        self.patchCapacity = patchCapacity
        state = try SharedPages(device: device, length: 4 * elements)
        patch = try mappedPatch ?? SharedPages(device: device, length: 4 * patchCapacity)
        sample = try mappedView ?? SharedPages(device: device, length: 4)
        guard patch.capacity >= patchCapacity*4, sample !== patch,
              sample.buffer.device.registryID == device.registryID,
              patch.buffer.device.registryID == device.registryID else { throw ComputeError.allocation }
    }

    public func submit(offset: UInt32, count: UInt32, base: UInt32, increment: UInt32,
                       view: UInt32, width: UInt32,
                       completion: @escaping @Sendable (Result<UInt64, ComputeError>) -> Void) throws {
        guard Int(view) <= elements - Int(width), Int(width)*4 <= sample.capacity,
              Int(offset) <= elements - Int(count), Int(base) <= patchCapacity - Int(count),
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { throw ComputeError.encoding }
        var args = SIMD4<UInt32>(offset, count, base, increment)
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(state.buffer, offset: 0, index: 0)
        encoder.setBuffer(patch.buffer, offset: 0, index: 1)
        encoder.setBytes(&args, length: MemoryLayout.size(ofValue: args), index: 2)
        var roi = SIMD2<UInt32>(view, width)
        encoder.setBuffer(sample.buffer, offset: 0, index: 3)
        encoder.setBytes(&roi, length: MemoryLayout.size(ofValue: roi), index: 4)
        encoder.dispatchThreads(MTLSize(width: elements, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: min(256,pipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
        encoder.endEncoding()
        command.addCompletedHandler { cb in
            guard cb.status == .completed, cb.gpuStartTime > 0, cb.gpuEndTime > cb.gpuStartTime
            else { completion(.failure(.execution)); return }
            completion(.success(UInt64((cb.gpuEndTime - cb.gpuStartTime) * 1e9)))
        }
        command.commit()
    }
}
