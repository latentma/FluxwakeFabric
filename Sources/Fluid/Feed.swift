import Foundation

enum ViewerAction: Sendable {
    case pulse(SIMD3<Float>), move(SIMD3<Float>), reset, togglePause, quit
}

struct ViewerFrame: Sendable {
    let pressure: [Float]
    let step: UInt64
    let hz: Double
    let nodeMS: [Double]
    let communicationMS, presentedFPS: Double
    let sphere: SIMD3<Float>
    let radius: Float
    var paused: Bool
    let started: UInt64
    let ready: UInt64
}

struct Timing: Codable {
    var step: UInt64
    var started, ready: UInt64
    var gpuMS: [Double]
    var communicationMS: Double
    var completed: UInt64?
    var imageMS: Double?
    var presented: Double?
}

/// The only lock shared with the window is a short metadata handoff.
/// Frame storage is immutable. Rendering never waits for a neighbor or a GPU fence.
final class ViewerFeed: @unchecked Sendable {
    let output: URL?
    let transport: String
    let size, total: Int
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    func start() { gate.signal() }
    func waitForViewer() { gate.wait() }
    private var shown = [Double]()
    var fps: Double {
        lock.withLock {
            guard let a = shown.first, let b = shown.last, b > a else { return 0 }
            return Double(shown.count-1)/(b-a)
        }
    }
    private var done = false
    private var error: String?
    private var actions = [ViewerAction]()
    private var view: ViewerFrame?
    private var times = [Timing]()
    private var first = 1
    private var evicted = 0
    private let limit = 300_000

    init(_ config: Config) {
        output = config.output
        transport = config.nodes == 1 ? "Local" : config.transport.uppercased()
        size = config.size
        total = config.steps
    }

    var failure: String? { lock.withLock { error } }
    var isFinished: Bool { lock.withLock { done } }
    func finish(_ message: String? = nil) { lock.withLock { done = true; error = message } }
    func latest() -> ViewerFrame? { lock.withLock { view } }
    func nextActions() -> [ViewerAction] { lock.withLock { let a = actions; actions = []; return a } }

    func send(_ event: ViewerAction) {
        lock.withLock {
            if case .quit = event { actions = [.quit]; return }
            if case .move = event, case .move? = actions.last { actions.removeLast() }
            if actions.count < 64 { actions.append(event) }
        }
    }

    func publish(_ frame: ViewerFrame?, _ timing: Timing?) {
        lock.withLock {
            if let frame { view = frame }
            guard let timing else { return }
            if times.count == limit {
                first += limit
                evicted += limit
                times.removeAll(keepingCapacity:true)
            }
            times.append(timing)
        }
    }

    func didRender(_ step: UInt64, _ gpuMS: Double) {
        lock.withLock {
            let i = Int(step) - first
            if times.indices.contains(i), times[i].imageMS == nil { times[i].imageMS = gpuMS }
        }
    }

    func didPresent(_ step: UInt64, _ seconds: Double) {
        guard seconds > 0 else { return }
        lock.withLock {
            let i = Int(step) - first
            if times.indices.contains(i), times[i].presented == nil {
                times[i].presented = seconds
                shown.append(seconds)
                if shown.count > 61 { shown.removeFirst() }
            }
        }
    }

    func report() throws {
        let (rows,skipped) = lock.withLock { (times,evicted) }
        if let output {
            try JSONEncoder().encode(rows).write(to:output.appendingPathComponent("timings.json"),options:.atomic)
        }
        guard let a = rows.first, let b = rows.last else { return }
        let shown = rows.compactMap(\.presented)
        let gap = zip(shown,shown.dropFirst()).map { ($1-$0)*1000 }
        let elapsed = Double(b.ready-a.started)*1e-9
        let fps = shown.count < 2 ? 0 : Double(shown.count-1)/(shown.last!-shown[0])
        let field = rows.map { Double($0.ready-$0.started)/1e6 }
        let age = rows.compactMap { r in r.presented.map { ($0-Double(r.started)*1e-9)*1000 } }
        func pct(_ x: [Double], _ f:Double) -> Double {
            x.isEmpty ? 0 : x.sorted()[Int(ceil(Double(x.count)*f))-1]
        }
        if let end = b.completed {
            let total = rows.compactMap { row in row.completed.map { Double($0-row.started)*1e-6 } }
            let completedRate = Double(total.count)*1e9/Double(end-a.started)
            let late = total.filter { $0 > 1000.0/60 }.count
            print("LAB_TRACE frames=\(total.count) offscreen_hz=\(completedRate) wall_p50_ms=\(pct(total,0.50)) wall_p99_ms=\(pct(total,0.99)) over_budget=\(late) trace_gpu_p99_ms=\(pct(rows.compactMap(\.imageMS),0.99))")
        }
        print("LAB_STATS samples=\(rows.count) evicted=\(skipped) elapsed=\(elapsed) updates_hz=\(Double(rows.count)/elapsed) field_p50_ms=\(pct(field,0.5)) field_p99_ms=\(pct(field,0.99)) missed=\(field.filter{$0>1000/60}.count) shown=\(shown.count) fps=\(fps) gap_p99_ms=\(pct(gap,0.99)) latency_p50_ms=\(pct(age,0.5))")
    }
}
