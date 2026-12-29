import ClusterMemoryBus
import Darwin
import Metal
import MetalCore

/// Independent CPU oracle on the master. Keep only the committed state.
/// A scalar bias represents all the uniform increments since the last seed.
/// The steady-state CPU touches the patch and returned view, not the full vector.
final class ResidentReference {
    let state: SharedPages
    private let c: Config
    private let values: UnsafeMutablePointer<Float>
    private var bias: Float = 0
    private(set) var tick = 0
    private var elements: Int { c.bytes/4 }
    private var width: Int { c.patchBytes/4 }

    init(_ c: Config, _ device: MTLDevice, base: Int = 0) throws {
        self.c = c
        state = try SharedPages(device: device, length: c.bytes)
        values = state.address.bindMemory(to: Float.self, capacity: c.bytes/4)
        // Two owners address disjoint ranges of the same global vector.
        for i in 0..<c.bytes/4 {
            let global = base + i
            values[i] = Float(((global &* 31) ^ (global >> 13)) & 0x3fffff)
        }
    }

    func materializeCheckpoint() {
        if bias == 0 { return }
        for i in 0..<elements { values[i] += bias }
        bias = 0
    }

    func operation(_ session: UInt64, patch: SharedPages) -> ResidentCommand {
        // Visit both ends, then stride across the vector. Every fourth step has
        // no upload and queries a region modified by an earlier operation.
        let slots = (elements - 1)/width + 1
        func start(_ t: Int) -> Int {
            let index = t % 8 == 1 ? slots-1 : (t &* 65537) % slots
            return min(index * width, elements - width)
        }
        let first = start(tick)
        let count = tick % 4 == 3 ? 0 : (tick % 4 == 2 ? max(1,width/2) : width)
        let view = count == 0 ? start(tick-2) : first
        let ptr = patch.address.assumingMemoryBound(to: Float.self)
        let base = c.dense ? first : 0
        for i in 0..<count { ptr[base+i] = deltaValue(i) }
        return ResidentCommand(.step, session: session, tick: UInt32(tick), size: UInt32(elements),
            dense: c.dense, offset: UInt32(first), count: UInt32(count),
            view: UInt32(view), width: UInt32(width), increment: UInt32(tick%4+1))
    }

    private func deltaValue(_ i: Int) -> Float { Float(1 + ((tick &* 13 + i &* 7) & 15)) }

    func checkAndCommit(_ operation: ResidentCommand, output: SharedPages) throws {
        let beginning = Int(operation.offset), end = beginning + Int(operation.count)
        let offset = Int(operation.view)
        let result = output.address.assumingMemoryBound(to: Float.self)
        let newBias = bias + Float(operation.increment)
        // Verify exactly the same ROI in both variants. Entire state is audited
        // separately. Integer-valued FP32 stays exact for all allowed tick counts.
        for i in offset..<(offset + width) {
            let change: Float = i >= beginning && i < end ? deltaValue(i - beginning) : 0
            let expected = values[i] + change + newBias
            let got = result[c.dense ? i : i - offset]
            guard got.bitPattern == expected.bitPattern else {
                throw BusError("ROI mismatch tick=\(tick) element=\(i) got=\(got) expected=\(expected)")
            }
        }
        for i in beginning..<end { values[i] += deltaValue(i - beginning) }
        bias = newBias
        tick += 1
    }

    func audit(_ returned: SharedPages) throws -> UInt64 {
        let out = returned.address.assumingMemoryBound(to: Float.self)
        var sum: UInt64 = 0
        for i in 0..<elements {
            let expected = values[i]+bias
            guard out[i].bitPattern == expected.bitPattern else {
                throw BusError("Full audit mismatch at \(i) got=\(out[i]) expected=\(expected)")
            }
            sum &+= UInt64(out[i].bitPattern)
        }
        return sum
    }
}
