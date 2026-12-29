import Foundation
import Metal
import ClusterMemoryBus

private func run(_ c: Config, _ feed: ViewerFeed) throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw BusError("Metal device unavailable") }
    let start: Checkpoint? = c.rank == 0 ? try c.resume.map { try Checkpoint.read($0,size:c.size) } : nil
    let exporter = (c.export || c.trace) ? try FrameExporter(device:device,folder:c.output!) : nil
    var exported = [Int]()
    let wave = try Wave(c,device)
    let mesh = wave.mesh
    var position = start?.ball ?? SIMD3<Float>(repeating:0.5)
    let setup = try mesh.control(Directive(ball:position,bits:start == nil ? Directive.reset:Directive.load),0)
    if setup.has(Directive.load) {
        var data = start?.data ?? Data()
        try mesh.snapshot(&data,loading:true)
        try wave.unpack(data)
    }
    try wave.prepare(setup)
    print("LAB_READY rank=\(c.rank) nodes=\(c.nodes) cells=\(c.cells) transport=\(feed.transport) route=\(c.route)")
    var events = [Int:Directive]()
    var step = 0, paused = false, quitting = false
    var tick: UInt64 = 1
    var pending = Directive(ball:position)
    var deadline = now()
    let interval = c.hz == 0 ? 0:UInt64(1_000_000_000/c.hz)
    var last: Data?
    while true {
        if c.rank == 0 {
            if interval > 0 {
                let t = now()
                if t < deadline { Thread.sleep(forTimeInterval:Double(deadline-t)*1e-9) }
            }
            if c.steps > 0 && step == c.steps { quitting = true }
            for event in feed.nextActions() {
                switch event {
                case .move(let p): position = p; pending.bits |= Directive.move
                case .pulse(let p): pending.source = p; pending.bits |= Directive.pulse
                case .reset: position = SIMD3(repeating:0.5); pending = Directive(bits:Directive.reset)
                case .togglePause: paused.toggle()
                case .quit: quitting = true
                }
            }
            if c.scripted && step == 10 { pending.source = SIMD3(0.45,0.44,0.19); pending.bits |= Directive.pulse }
            if c.scripted && step == 20 { position = SIMD3(0.45,0.6,0.55); pending.bits |= Directive.move }
            pending.ball = position
            if c.checkpoint > 0 && (step+1) % c.checkpoint == 0 { pending.bits |= Directive.save }
        }
        let begin = now()
        if interval > 0 { deadline = max(deadline+interval,begin) }
        let message = quitting ? Directive(bits:Directive.stop) : (paused ? Directive(bits:Directive.idle) : pending)
        let d = try mesh.control(message,tick)
        tick += 1
        if d.has(Directive.stop) { break }
        if d.has(Directive.idle) {
            if c.rank == 0 {
                if var old = feed.latest(), !old.paused {
                    old.paused = true
                    feed.publish(old,nil)
                }
                Thread.sleep(forTimeInterval:0.06)
            }
            continue
        }
        pending = Directive(ball:position)
        var communication = Double(now()-begin)*1e-6
        if c.verify && c.rank == 0 && d.has(Directive.move | Directive.pulse | Directive.reset) { events[step] = d }
        let (gpu,halo) = try autoreleasepool { try wave.advance(d) }
        step += 1
        let gather = now()
        let (image,times) = try mesh.collect(UInt64(step),gpu)
        let ready = now()
        communication += halo + Double(ready-gather)*1e-6
        if c.rank == 0 {
            let dt = Double(ready-(feed.latest()?.ready ?? begin))
            let frame = ViewerFrame(pressure:image,step:UInt64(step),hz:1e9/max(1,dt),nodeMS:times,
                                  communicationMS:communication,presentedFPS:feed.fps,
                                  sphere:d.ball,radius:Wave.radius,paused:false,started:begin,ready:ready)
            if c.export, let exporter, exported.count < 6, step >= 1 + exported.count*(c.steps-1)/5 {
                try exporter.save(frame,index:exported.count+1)
                exported.append(step)
                if exported.count == 6 {
                    try JSONEncoder().encode(exported).write(to:c.output!.appendingPathComponent("capture-steps.json"))
                }
            }
            var row = Timing(step:UInt64(step),started:begin,ready:ready,gpuMS:times,communicationMS:communication)
            if c.trace, let exporter {
                row.imageMS = try exporter.save(frame)
                row.completed = now()
            }
            feed.publish(frame,row)
        }
        last = nil
        if d.has(Directive.save) {
            var data = wave.pack()
            try mesh.snapshot(&data,loading:false)
            if c.rank == 0, let output = c.output {
                let (total,overflow) = (start?.step ?? 0).addingReportingOverflow(UInt64(step))
                guard !overflow else { throw BusError("Snapshot step overflow") }
                try Checkpoint(step:total,ball:d.ball,data:data).write(output.appendingPathComponent("snapshot.ffw"),size:c.size)
                print("LAB_CHECKPOINT step=\(total)")
                fflush(nil)
            }
            last = data
        }
    }
    if c.verify {
        var result = last ?? wave.pack()
        if last == nil { try mesh.snapshot(&result,loading:false) }
        if c.rank == 0 { try Audit.validate(c,device,start,events,step,result) }
    }
    print("LAB_PASS rank=\(c.rank) completed=\(step)")
}

@main
struct FluidApp {
    @MainActor static func main() {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.contains("--help") { print(Config.help); return }
            let c = try Config(args)
            if let url = c.output { try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true) }
            if c.probe { try Probe.run(c); return }
            let feed = ViewerFeed(c)
            if c.display {
                let group = DispatchGroup()
                DispatchQueue.global(qos:.userInitiated).async(group:group) {
                    feed.waitForViewer()
                    do { try run(c,feed); feed.finish() }
                    catch { feed.finish(String(describing:error)) }
                }
                do { try FluidViewer.run(feed) }
                catch { feed.send(.quit); feed.start(); group.wait(); throw error }
                group.wait()
                if let failure = feed.failure { throw BusError(failure) }
            } else {
                try run(c,feed)
            }
            if c.rank == 0 { try feed.report() }
        } catch {
            FileHandle.standardError.write(Data("LAB_ERROR \(error)\n".utf8))
            exit(1)
        }
    }
}
