import Dispatch
import Metal

/// Single background owner. Wait before a slot changes hands between GPU and RDMA.
/// After any timeout or GPU failure retire the session, never reuse the in-flight pages.
public final class SlabPool {
    public enum Failure: Error {
        case invalidSlotOrRange, busy, timeout, failedGPU(String)
    }

    public let pages: [SharedPages]
    public private(set) var copyCount = 0

    private struct Flight {
        let command: MTLCommandBuffer
        let done: DispatchSemaphore
    }
    private var flights: [Flight?]
    private let capacity: Int
    private let timeoutMS: Int
    private let queue: MTLCommandQueue
    private let byteCopy: MTLComputePipelineState

    public init(device: MTLDevice, slots: Int, capacity: Int, timeoutMS: Int) throws {
        guard slots > 0, capacity > 0, capacity <= UInt32.max, timeoutMS > 0,
              timeoutMS <= Int.max / 1_000_000 else { throw Failure.invalidSlotOrRange }
        guard let q = device.makeCommandQueue() else { throw ComputeError.allocation }
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        kernel void copySlabBytes(device const uchar *src [[buffer(0)]],
                                  device uchar *dst [[buffer(1)]],
                                  constant ulong2 &base [[buffer(2)]],
                                  uint i [[thread_position_in_grid]]) {
            dst[base.y + i] = src[base.x + i];
        }
        """
        let library = try device.makeLibrary(source: source, options: nil)
        guard let fn = library.makeFunction(name: "copySlabBytes") else { throw ComputeError.pipeline }
        byteCopy = try device.makeComputePipelineState(function: fn)
        queue = q
        self.capacity = capacity
        self.timeoutMS = timeoutMS
        pages = try (0..<slots).map { _ in try SharedPages(device: device, length: capacity) }
        flights = Array(repeating: nil, count: slots)
    }

    public func enqueue(slot: Int, matrix: SharedPages, offset: Int, length: Int, sending: Bool) throws {
        guard pages.indices.contains(slot), length > 0, length <= capacity,
              offset >= 0, offset <= matrix.capacity - length,
              matrix.buffer.device.registryID == queue.device.registryID,
              !pages.contains(where: { $0 === matrix }) else { throw Failure.invalidSlotOrRange }
        guard flights[slot] == nil else { throw Failure.busy }
        guard let command = queue.makeCommandBuffer() else { throw ComputeError.encoding }
        let slab = pages[slot].buffer
        let src = sending ? matrix.buffer : slab
        let dst = sending ? slab : matrix.buffer
        let from = sending ? offset : 0
        let to = sending ? 0 : offset

        // macOS MTLBlitCommandEncoder requires a multiple-of-four copy size.
        // No rounding up: adjacent payload bytes and padding must not be touched.
        let prefix = offset % 4 == 0 ? length - length % 4 : 0
        if prefix > 0 {
            guard let encoder = command.makeBlitCommandEncoder() else { throw ComputeError.encoding }
            encoder.copy(from: src, sourceOffset: from, to: dst, destinationOffset: to, size: prefix)
            encoder.endEncoding()
        }
        let remainder = length - prefix
        if remainder > 0 {
            guard let encoder = command.makeComputeCommandEncoder() else { throw ComputeError.encoding }
            var base = SIMD2<UInt64>(UInt64(from + prefix), UInt64(to + prefix))
            encoder.setComputePipelineState(byteCopy)
            encoder.setBuffer(src, offset: 0, index: 0)
            encoder.setBuffer(dst, offset: 0, index: 1)
            encoder.setBytes(&base, length: MemoryLayout<SIMD2<UInt64>>.stride, index: 2)
            encoder.dispatchThreads(MTLSize(width: remainder, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: min(remainder, 256, byteCopy.maxTotalThreadsPerThreadgroup),
                                              height: 1, depth: 1))
            encoder.endEncoding()
        }
        let done = DispatchSemaphore(value: 0)
        command.addCompletedHandler { _ in done.signal() }
        flights[slot] = Flight(command: command, done: done)
        command.commit()
        copyCount += 1
    }

    public func wait(slot: Int) throws {
        guard flights.indices.contains(slot) else { throw Failure.invalidSlotOrRange }
        guard let pending = flights[slot] else { return }
        guard pending.done.wait(timeout: .now() + .milliseconds(timeoutMS)) == .success else {
            throw Failure.timeout
        }
        guard pending.command.status == .completed, pending.command.error == nil else {
            throw Failure.failedGPU(String(describing: pending.command.error))
        }
        flights[slot] = nil
    }
}
