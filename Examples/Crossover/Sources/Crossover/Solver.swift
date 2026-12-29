import Foundation
import Metal
import ClusterMemoryBus
import MetalCore

final class Solver {
    let device: MTLDevice
    let pipeline: MTLComputePipelineState
    let queue: MTLCommandQueue

    init() throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(),
              let path = Bundle.module.url(forResource: "Oscillator", withExtension: "metal")
        else { throw ComputeError.allocation }
        device = d
        queue = q
        let options = MTLCompileOptions()
        options.mathMode = .safe
        options.mathFloatingPointFunctions = .precise
        let library = try d.makeLibrary(source: String(contentsOf: path, encoding: .utf8), options: options)
        guard let function = library.makeFunction(name: "sweep") else { throw ComputeError.pipeline }
        pipeline = try d.makeComputePipelineState(function: function)
    }

    func submit(_ input: SharedPages, _ output: SharedPages, _ n: Int, _ steps: UInt32) throws -> MTLCommandBuffer {
        guard n > 0, n <= min(input.capacity,output.capacity)/16,
              let c = queue.makeCommandBuffer(), let e = c.makeComputeCommandEncoder()
        else { throw ComputeError.encoding }
        var length = steps
        e.setComputePipelineState(pipeline)
        e.setBuffer(input.buffer, offset: 0, index: 0)
        e.setBuffer(output.buffer, offset: 0, index: 1)
        e.setBytes(&length, length: 4, index: 2)
        e.dispatchThreads(MTLSize(width: n, height: 1, depth: 1),
                          threadsPerThreadgroup: MTLSize(width: min(256, pipeline.maxTotalThreadsPerThreadgroup),
                                                         height: 1, depth: 1))
        e.endEncoding()
        c.commit()
        return c
    }

    func finish(_ c: MTLCommandBuffer) throws -> UInt64 {
        c.waitUntilCompleted()
        guard c.status == .completed, c.gpuEndTime > c.gpuStartTime else { throw ComputeError.execution }
        return UInt64((c.gpuEndTime - c.gpuStartTime) * 1e9)
    }
}

// Independent Double spot check, including the same trapezoid for the dissipation diagnostic.
func spot(_ p: SIMD4<Float>, _ steps: UInt32, _ result: SIMD4<Float>) throws -> Double {
    let k = Double(p.x), c = Double(p.y), b = Double(p.z), f = Double(p.w)
    let h = 1.0/1024.0
    func a(_ x: Double, _ v: Double) -> Double { f - k*x - c*v - b*x*x*x }
    var x = 0.0, v = 0.0, peak = 0.0, loss = 0.0
    for _ in 0..<steps {
        let a1 = a(x,v)
        let v2 = v + h*a1/2
        let a2 = a(x+h*v/2,v2)
        let v3 = v + h*a2/2
        let a3 = a(x+h*v2/2,v3)
        let v4 = v + h*a3
        let a4 = a(x+h*v3,v4)
        let old = v
        x += (v+2*(v2+v3)+v4)*(h/6)
        v += (a1+2*(a2+a3)+a4)*(h/6)
        peak = max(peak,abs(x))
        loss += c*h*0.5*(old*old+v*v)
    }
    let target = [x,v,peak,loss]
    var error = 0.0
    for i in 0..<4 {
        let diff = abs(Double(result[i])-target[i])
        guard diff.isFinite, diff < 0.001 else { throw BusError("CPU spot check failed at field \(i)") }
        error = max(error,diff)
    }
    return error
}
