import Foundation
import Metal
import MetalCore
import ClusterMemoryBus

private struct Grid {
    var n, depth, origin, distributed: UInt32
    var center, source: SIMD4<Float>
    var reset, rebuild, restore, pad: UInt32
}

final class Wave {
    static let radius: Float = 0.123
    let mesh: Mesh
    let config: Config
    let pressure, velocity, mask: SharedPages
    private let queue: MTLCommandQueue
    private let pipelines: [MTLComputePipelineState]
    private var parameters: Grid

    init(_ config: Config, _ device: MTLDevice) throws {
        self.config = config
        guard let queue = device.makeCommandQueue(),
              let file = Bundle.module.url(forResource:"Wave",withExtension:"metal")
        else { throw BusError("Missing Metal queue or wave kernels") }
        self.queue = queue
        let options = MTLCompileOptions()
        options.mathMode = .safe
        options.mathFloatingPointFunctions = .precise
        let library = try device.makeLibrary(source:String(contentsOf:file,encoding:.utf8),options:options)
        pipelines = try ["prepareField","velocities","pressures","visualize"].map { name in
            guard let f = library.makeFunction(name:name) else { throw BusError("Missing kernel \(name)") }
            return try device.makeComputePipelineState(function:f)
        }
        pressure = try SharedPages(device:device,length:config.cells*4)
        velocity = try SharedPages(device:device,length:config.cells*16)
        mask = try SharedPages(device:device,length:config.cells)
        parameters = Grid(n:UInt32(config.size),depth:UInt32(config.depth),
            origin:UInt32(config.rank*config.depth),distributed:config.nodes > 1 ? 1:0,
            center:.zero,source:.zero,reset:0,rebuild:0,restore:0,pad:0)
        mesh = try Mesh(config,device)
    }

    private func run(_ passes: [Int]) throws -> Double {
        guard let cmd = queue.makeCommandBuffer() else { throw BusError("Cannot allocate wave command") }
        for pass in passes {
            guard let e = cmd.makeComputeCommandEncoder() else { throw BusError("Cannot encode wave") }
            let pipe = pipelines[pass]
            e.setComputePipelineState(pipe)
            e.setBuffer(pressure.buffer,offset:0,index:0)
            if pass == 3 {
                e.setBuffer(mesh.preview.buffer,offset:0,index:1)
                e.setBytes(&parameters,length:MemoryLayout<Grid>.stride,index:2)
            } else {
                e.setBuffer(velocity.buffer,offset:0,index:1)
                e.setBuffer(mask.buffer,offset:0,index:2)
                e.setBuffer((pass == 1 ? mesh.high:mesh.low).buffer,offset:0,index:3)
                e.setBytes(&parameters,length:MemoryLayout<Grid>.stride,index:4)
                if pass > 0 {
                    e.setBuffer((pass == 1 ? mesh.next:mesh.previous).buffer,offset:0,index:5)
                }
            }
            let count = pass == 3 ? config.samples:config.cells
            e.dispatchThreads(MTLSize(width:count,height:1,depth:1),
                threadsPerThreadgroup:MTLSize(width:min(256,pipe.maxTotalThreadsPerThreadgroup),height:1,depth:1))
            e.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { throw cmd.error ?? BusError("GPU wave failure") }
        return (cmd.gpuEndTime-cmd.gpuStartTime)*1000
    }

    @discardableResult
    func prepare(_ d: Directive) throws -> Double {
        parameters.center = SIMD4(d.ball,Self.radius)
        parameters.source = SIMD4(d.source,d.has(Directive.pulse) ? 1:0)
        parameters.reset = d.has(Directive.reset) ? 1:0
        parameters.rebuild = d.has(Directive.reset | Directive.move | Directive.load) ? 1:0
        parameters.restore = d.has(Directive.load) ? 1:0
        return try run([0])
    }

    func advance(_ d: Directive) throws -> (Double,Double) {
        var gpu = 0.0
        if d.has(Directive.reset | Directive.move | Directive.pulse) { gpu = try prepare(d) }
        let first = now()
        try mesh.halo(pressure:true)
        var link = now()-first
        gpu += try run([1])
        let second = now()
        try mesh.halo(pressure:false)
        link += now()-second
        gpu += try run([2,3])
        return (gpu, Double(link)*1e-6)
    }

    func pack() -> Data {
        let p = pressure.address.assumingMemoryBound(to:Float.self)
        let v = velocity.address.assumingMemoryBound(to:SIMD4<Float>.self)
        var blob = Data(count:config.cells*16)
        blob.withUnsafeMutableBytes { bytes in
            let dest = bytes.bindMemory(to:SIMD4<Float>.self)
            for i in 0..<config.cells { dest[i] = SIMD4(p[i],v[i].x,v[i].y,v[i].z) }
        }
        return blob
    }

    func unpack(_ data: Data) throws {
        guard data.count >= config.cells*16 else { throw BusError("Short field") }
        let p = pressure.address.assumingMemoryBound(to:Float.self)
        let v = velocity.address.assumingMemoryBound(to:SIMD4<Float>.self)
        data.withUnsafeBytes { bytes in
            for i in 0..<config.cells {
                let a = bytes.loadUnaligned(fromByteOffset:i*16,as:SIMD4<Float>.self)
                p[i] = a.x
                v[i] = SIMD4(a.y,a.z,a.w,0)
            }
        }
    }
}

func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
