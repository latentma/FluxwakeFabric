import Foundation
import Metal
import ClusterMemoryBus
import MetalCore

private let cases = 262_144
private let bytes = cases * MemoryLayout<SIMD4<Float>>.stride
private let warmups = 2
private let repeats = 10
private let depths: [UInt32] = [16, 128, 1_024, 4_096, 8_192]
private let schedule = depths.flatMap { Array(repeating: $0, count: warmups + repeats) }
private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

private final class Solver {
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

    func run(_ input: SharedPages, _ output: SharedPages, _ n: Int, _ steps: UInt32) throws -> UInt64 {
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
        c.waitUntilCompleted()
        guard c.status == .completed, c.gpuEndTime > c.gpuStartTime else { throw ComputeError.execution }
        return UInt64((c.gpuEndTime - c.gpuStartTime) * 1e9)
    }
}

// A registered page-aligned prefix of a larger, read-only input array.
// Each link owns a distinct output buffer.
private final class Part: PageRegion {
    let owner: SharedPages
    let address: UnsafeMutableRawPointer
    let capacity = bytes
    init(_ input: SharedPages, part: Int) throws {
        guard part >= 0, part < 3, (part+1)*bytes <= input.capacity else { throw BusError("Bad subarray") }
        owner = input
        address = input.address + part*bytes
    }
}

private struct RemoteSample {
    let gpuNS, totalNS: UInt64
}

// One owner on a private serial queue per connection. Only the host reads
// the result after the corresponding DispatchGroup has drained.
private final class Lane: @unchecked Sendable {
    let id: UInt32
    let channel: ThunderboltChannel
    let output: SharedPages
    private let queue: DispatchQueue
    private var sample: Result<RemoteSample, Error>?

    init(_ id: UInt32, _ device: MTLDevice, _ source: Part, _ local: String, _ peer: String,
         _ port: UInt16, master: Bool) throws {
        self.id = id
        output = try SharedPages(device: device, length: bytes)
        queue = DispatchQueue(label: "sweep.peer.\(id)")
        channel = try ThunderboltChannel(master: master, reverse: true, host: peer, local: local,
            port: port, bytes: bytes, rounds: UInt32(schedule.count), timeoutMS: 120_000,
            regions: [source, output])
    }

    func launch(_ session: UInt64, _ index: UInt32, _ group: DispatchGroup) {
        queue.async(group: group) { [self] in
            sample = Result {
                let t = now()
                let request = TileCommand(.run, session: session, link: id, sequence: index, job: index)
                try channel.sendTile(request)
                _ = try channel.transfer(pool: 0, phase: 2*index, sending: true)
                _ = try channel.transfer(pool: 1, phase: 2*index+1, sending: false)
                let response = try channel.receiveTile()
                try request.checkReply(response)
                return RemoteSample(gpuNS: response.gpuNS, totalNS: now()-t)
            }
        }
    }

    func collect() throws -> RemoteSample {
        guard let value = sample else { throw BusError("Missing reply") }
        sample = nil
        return try value.get()
    }

    func serve(_ session: UInt64, _ solver: Solver, _ input: SharedPages) throws {
        for (j,steps) in schedule.enumerated() {
            try autoreleasepool {
                let index = UInt32(j)
                let request = try channel.receiveTile()
                try request.checkRequest(session: session, link: id, next: index, jobs: UInt32(schedule.count))
                guard request.kind == .run, request.job == index else { throw BusError("Incorrect run") }
                _ = try channel.transfer(pool: 0, phase: 2*index, sending: false)
                let gpuNS = try solver.run(input,output,cases,steps)
                _ = try channel.transfer(pool: 1, phase: 2*index+1, sending: true)
                try channel.sendTile(request.reply(gpuNS: gpuNS))
            }
        }
        let stop = try channel.receiveTile()
        try stop.checkRequest(session: session, link: id, next: UInt32(schedule.count), jobs: UInt32(schedule.count))
        guard stop.kind == .finish else { throw BusError("Missing end marker") }
        try channel.sendTile(stop.reply())
        print("SWEEP_DONE \(id) \(schedule.count)")
    }
}

private func fill(_ input: SharedPages, trial: Int) {
    let p = input.address.assumingMemoryBound(to: SIMD4<Float>.self)
    for i in 0..<(cases*3) {
        // Full Cartesian grid. Rotate the order to exercise all links at every depth.
        let j = (i + 104729*trial) % (cases*3)
        p[i] = SIMD4(1 + Float(j % 64)/16, 0.06 + Float((j/64) % 32)/64,
                     0.01 + Float((j/2048) % 32)/64, 0.3 + Float(j/65536)/10)
    }
}

// Independent Double spot check, including the same trapezoid for the dissipation diagnostic.
private func spot(_ p: SIMD4<Float>, _ steps: UInt32, _ result: SIMD4<Float>) throws -> Double {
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

private func master(_ args: [String], _ solver: Solver, _ session: UInt64, _ port: UInt16) throws {
    let input = try SharedPages(device: solver.device, length: bytes*3)
    let full = try SharedPages(device: solver.device, length: bytes*3)
    let home = try SharedPages(device: solver.device, length: bytes)
    let peers = try [1,2].map { i in
        try Lane(UInt32(i), solver.device, Part(input,part:i), args[2*i+1], args[2*i+2], port, master:true)
    }
    print("SWEEP_HEADER steps,trial,first,cases,bytes,single_ns,cluster_ns,solo_gpu_ns,local_gpu_ns,peer1_gpu_ns,peer2_gpu_ns,peer1_ns,peer2_ns,checked_bytes,max_abs_error")
    for (j,steps) in schedule.enumerated() {
        try autoreleasepool {
            let trial = j % (warmups+repeats) - warmups
            fill(input,trial:j)
            var solo: UInt64 = 0, team: UInt64 = 0, soloGPU: UInt64 = 0, localGPU: UInt64 = 0
            var remote = [RemoteSample]()
            func single() throws {
                let start = now()
                soloGPU = try solver.run(input,full,3*cases,steps)
                solo = now()-start
            }
            func cluster() throws {
                let start = now()
                let group = DispatchGroup()
                for peer in peers { peer.launch(session,UInt32(j),group) }
                do { localGPU = try solver.run(input,home,cases,steps) }
                catch { group.wait(); throw error }
                group.wait()
                remote = try peers.map { try $0.collect() }
                team = now()-start
            }
            let soloFirst = j.isMultiple(of:2)
            if soloFirst { try single(); try cluster() } else { try cluster(); try single() }
            var error = 0.0
            for (i,out) in ([home]+peers.map(\.output)).enumerated() {
                let ref = full.address + i*bytes
                guard memcmp(out.address,ref,bytes) == 0 else { throw BusError("Mismatched shard \(i)") }
                for idx in [0,cases/2,cases-1,(j*1999+i*1301)%cases] {
                    let p = input.address.assumingMemoryBound(to: SIMD4<Float>.self)[i*cases+idx]
                    let v = out.address.assumingMemoryBound(to: SIMD4<Float>.self)[idx]
                    error = max(error,try spot(p,steps,v))
                }
            }
            let fields: [String] = [String(steps),String(trial),soloFirst ? "single":"cluster",String(3*cases),
                String(4*bytes),String(solo),String(team),String(soloGPU),String(localGPU),
                String(remote[0].gpuNS),String(remote[1].gpuNS),String(remote[0].totalNS),
                String(remote[1].totalNS),String(3*bytes),String(error)]
            print("SWEEP_ROW " + fields.joined(separator:","))
        }
    }
    for peer in peers {
        let stop = TileCommand(.finish, session:session,link:peer.id,sequence:UInt32(schedule.count))
        try peer.channel.sendTile(stop)
        try stop.checkReply(peer.channel.receiveTile())
    }
    print("SWEEP_DONE 0 \(schedule.count)")
}

@main struct Sweep {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let usage = BusError("Sweep master SESSION PORT LOCAL_1 WORKER_1 LOCAL_2 WORKER_2 or Sweep worker SESSION PORT LINK LOCAL HOST")
        guard args.count >= 3, let session = UInt64(args[1]), session > 0,
              let port = UInt16(args[2]), port > 1024 else { throw usage }
        let solver = try Solver()
        switch args[0] {
        case "master" where args.count == 7:
            try master(args,solver,session,port)
        case "worker" where args.count == 6:
            guard let id = UInt32(args[3]), (1...2).contains(id) else { throw usage }
            let input = try SharedPages(device:solver.device,length:bytes)
            let lane = try Lane(id,solver.device,Part(input,part:0),args[4],args[5],port,master:false)
            try lane.serve(session,solver,input)
        default:
            throw usage
        }
    }
}
