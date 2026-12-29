import AppKit
import ClusterMemoryBus
import ImageIO
import Metal
import QuartzCore
import UniformTypeIdentifiers
import simd

private typealias Point3 = SIMD3<Float>
private typealias Quad = SIMD4<Float>

// World space points right along solver Z. The normalized solver coordinates
// and the projected mouse ray use exactly the same transformation as Optics.
private struct Lens {
    static let defaultYaw: Float = -0.34
    static let defaultPitch: Float = 0.33
    static let defaultDistance: Float = 5.55
    static let defaultGain = 2.2
    let eye, forward, right, up, ball, output: Quad

    init(scene: ViewerFrame, width: Int, height: Int, yaw: Float,
         pitch: Float, distance: Float, gain: Float) {
        let aim = Point3(0, -0.08, 0)
        let offset = Point3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        let r = simd_normalize(simd_cross(-offset, Point3(0, 1, 0)))
        let halfFOV = max(0.325, 0.46 * Float(height) / Float(width))
        eye = Quad(aim + distance * offset, halfFOV)
        forward = Quad(-offset, 0)
        right = Quad(r, 0)
        up = Quad(simd_cross(r, -offset), 0)
        let p = scene.sphere
        ball = Quad((p.z - 0.5) * 3, (p.y - 0.5) * 2, (p.x - 0.5) * 2, scene.radius * 2)
        output = Quad(Float(width), Float(height), gain, Float(scene.nodeMS.count))
    }

    func pick(_ point: NSPoint, in size: NSSize) -> (hit: Bool, center: Point3)? {
        guard size.width > 0, size.height > 0 else { return nil }
        let u = Float((2 * point.x - size.width) / size.height)
        let v = Float((2 * point.y - size.height) / size.height)
        let origin = xyz(eye), center = xyz(ball)
        let ray = simd_normalize(xyz(forward) + eye.w * (u * xyz(right) - v * xyz(up)))
        let t = simd_dot(center - origin, ray)
        let hit = t > 0 && simd_length_squared(origin + t * ray - center) < ball.w * ball.w
        // Drag on a plane through the obstacle, facing the current camera.
        let f = xyz(forward)
        let p = origin + ray * (simd_dot(center - origin, f) / simd_dot(ray, f))
        return (hit, Point3(p.z / 2 + 0.5, p.y / 2 + 0.5, p.x / 3 + 0.5))
    }

    private func xyz(_ q: Quad) -> Point3 { Point3(q.x, q.y, q.z) }
}

@MainActor private final class Viewport: NSView {
    weak var controller: Console?
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override func makeBackingLayer() -> CALayer { CAMetalLayer() }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        controller?.press(convert(event.locationInWindow, from: nil))
    }
    override func mouseDragged(with event: NSEvent) {
        controller?.drag(convert(event.locationInWindow, from: nil), event: event)
    }
    override func mouseUp(with event: NSEvent) { controller?.lift() }
    override func rightMouseDragged(with event: NSEvent) { controller?.orbit(event) }
    override func scrollWheel(with event: NSEvent) {
        controller?.zoom(Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.005 : 0.06))
    }
    override func keyDown(with event: NSEvent) {
        guard let controller else { return }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case " ": if !event.isARepeat { controller.pause() }
        case "r": if !event.isARepeat { controller.reset() }
        case "o": if !event.isARepeat { controller.spin() }
        case "[", "-": controller.exposure(0.85)
        case "]", "=", "+": controller.exposure(1.18)
        default: super.keyDown(with: event)
        }
    }
}

@MainActor private final class Dashboard: NSView {
    let viewport = Viewport(frame: .zero)
    let pause = NSButton(title: "Pause", target: nil, action: nil)
    let orbit = NSButton(title: "Orbit", target: nil, action: nil)
    let reset = NSButton(title: "Reset", target: nil, action: nil)
    let gainSlider = NSSlider(value: Lens.defaultGain, minValue: 0.35, maxValue: 8, target: nil, action: nil)
    private let mint = NSColor(srgbRed: 0.40, green: 0.93, blue: 0.84, alpha: 1)
    private let lilac = NSColor(srgbRed: 0.76, green: 0.65, blue: 1, alpha: 1)
    private let orange = NSColor(srgbRed: 1, green: 0.69, blue: 0.38, alpha: 1)
    private let rose = NSColor(srgbRed: 1, green: 0.5, blue: 0.75, alpha: 1)
    private let soft = NSColor(srgbRed: 0.67, green: 0.76, blue: 0.86, alpha: 1)
    private var samples = [[Double]]()
    private var display: ViewerFrame?
    private var status = "Connecting…"
    private var transport = ""
    private var size = 0
    private var traceMS = 0.0
    override var isFlipped: Bool { true }

    func configure(_ owner: Console, feed: ViewerFeed) {
        wantsLayer = true
        viewport.controller = owner
        viewport.wantsLayer = true
        addSubview(viewport)
        for button in [pause, orbit, reset] {
            button.bezelStyle = .rounded
            button.target = owner
            addSubview(button)
        }
        pause.action = #selector(Console.pause)
        orbit.action = #selector(Console.spin)
        reset.action = #selector(Console.reset)
        gainSlider.target = owner
        gainSlider.action = #selector(Console.adjust)
        gainSlider.isContinuous = true
        gainSlider.setAccessibilityLabel("Pressure display gain")
        addSubview(gainSlider)
        transport = feed.transport
        size = feed.size
        needsLayout = true
    }

    override func layout() {
        super.layout()
        viewport.frame = NSRect(x: 0, y: 62, width: bounds.width, height: max(1, bounds.height - 188))
        for (i, button) in [reset, orbit, pause].enumerated() {
            button.frame = NSRect(x: bounds.width - 98 - CGFloat(i)*86, y: 15, width: 82, height: 32)
        }
        gainSlider.frame = NSRect(x: bounds.width - 388, y: 19, width: 110, height: 24)
    }

    func update(_ current: ViewerFrame?, gpu: Double, stopping: Bool) {
        status = stopping ? "Stopping…" : (current == nil ? "Connecting…" : (current!.paused ? "Paused" : "Live"))
        if let current {
            if current.step != display?.step {
                samples.append(current.nodeMS)
                if samples.count > 48 { samples.removeFirst() }
            }
            display = current
            pause.title = current.paused ? "Resume" : "Pause"
        }
        traceMS = gpu
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        let w = bounds.width, y = bounds.height - 126
        NSColor(srgbRed: 0.025, green: 0.052, blue: 0.095, alpha: 1).setFill()
        dirty.fill()
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                   _ color: NSColor, _ mono: Bool = false) {
            let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
                            : NSFont.systemFont(ofSize: size, weight: size >= 15 ? .semibold : .regular)
            (text as NSString).draw(at: NSPoint(x: x, y: y),
                                    withAttributes: [.font: font, .foregroundColor: color])
        }
        mint.setStroke()
        for i in 0..<3 {
            let path = NSBezierPath()
            let top = CGFloat(19 + i*6)
            path.move(to: NSPoint(x: 21, y: top))
            path.line(to: NSPoint(x: 34, y: top+7))
            path.line(to: NSPoint(x: 47, y: top))
            path.lineWidth = 2.2
            path.stroke()
        }
        label("Fluxwake Fabric", 60, 11, 17, .white)
        label("Acoustic pressure  /  " + transport, 60, 34, 12, soft)
        label(status, 236, 12, 15, status == "Live" ? mint : orange)
        if let f = display {
            let fps = f.presentedFPS > 0 ? String(format: "%.1f FPS", f.presentedFPS) : "— FPS"
            label(fps, 236, 34, 12, soft, true)
        }
        label(String(format: "Gain %.1f×", gainSlider.doubleValue), w-469, 22, 13, soft, true)
        let colors = [mint, lilac, orange, rose]
        if let f = display {
            let n = min(4, f.nodeMS.count)
            let column = (w - 32) / CGFloat(max(n + 1, 2))
            let bound = max(0.01, samples.flatMap { $0 }.max() ?? 1)
            for i in 0..<n {
                let x = CGFloat(i)*column + 22
                let color = colors[i]
                label(n == 1 ? "Local GPU" : "Rank \(i)   /   GPU", x, y+13, 12, color)
                let duration = String(format: "%.2f ms", f.nodeMS[i])
                label(duration, x, y+32, column < 180 ? 17 : 20, .white, true)
                let line = NSBezierPath()
                let width = max(8, column-122)
                for (j,row) in samples.enumerated() where row.indices.contains(i) {
                    let px = x + 102 + width * CGFloat(48 - samples.count + j) / 47
                    let point = NSPoint(x: px, y: y + 52 - CGFloat(row[i]/bound)*29)
                    if line.isEmpty { line.move(to: point) } else { line.line(to: point) }
                }
                color.setStroke()
                line.lineWidth = 1.5
                line.stroke()
            }
            let x = CGFloat(n)*column + 22
            label("Solver   /   step \(f.step)", x, y+13, 12, soft, true)
            label(String(format: "%.1f Hz", f.hz), x, y+32, 20, .white, true)
            let elapsed = f.ready >= f.started ? Double(f.ready-f.started)*1e-6 : 0
            label("\(size) × \(size) × \(size*3/2)     •     FP32", 22, y+65, 12, soft)
            let metrics = String(format: "Field %.2f ms   •   Comm %.2f ms   •   Trace %.2f ms",
                                 elapsed, f.communicationMS, traceMS)
            label(metrics, w*0.28, y+65, 12, soft, true)
            label("− pressure", w-186, y+65, 12, lilac)
            label("+ pressure", w-98, y+65, 12, orange)
        } else {
            label("Waiting for the first complete pressure field…", 22, y+22, 17, .white)
            label("Controls become active when a snapshot arrives.", 22, y+51, 13, soft)
        }
        NSColor(white: 1, alpha: 0.11).setFill()
        NSRect(x: 20, y: y+89, width: w-40, height: 1).fill()
        label("Click to pulse     ·     Drag the sphere to move     ·     Drag elsewhere to orbit     ·     Scroll to zoom     ·     Space to pause     ·     R to reset", 22, y+98, 12, soft)
    }
}

// Both output paths read sRGB bytes from their actual render target. The PNG
// encoder runs after the blit completes and never on the window's UI thread.
private final class Capture: @unchecked Sendable {
    let url: URL
    let buffer: MTLBuffer
    let width, height, pitch: Int

    init(_ command: MTLCommandBuffer, from texture: MTLTexture, folder: URL, index: Int) throws {
        url = folder.appendingPathComponent(String(format: "frame-%02d.png", index))
        width = texture.width
        height = texture.height
        pitch = ((width * 4 + 255) / 256) * 256
        guard let data = texture.device.makeBuffer(length: pitch * height, options: .storageModeShared)
        else { throw BusError("Cannot allocate capture storage") }
        buffer = data
        guard let blit = command.makeBlitCommandEncoder() else { throw BusError("Cannot encode capture") }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: data, destinationOffset: 0, destinationBytesPerRow: pitch,
                  destinationBytesPerImage: pitch * height)
        blit.endEncoding()
    }

    func save() -> Bool {
        let bytes = Data(bytes: buffer.contents(), count: buffer.length)
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let source = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: pitch, space: rgb, bitmapInfo: CGBitmapInfo(rawValue: flags),
                                  provider: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let sink = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(sink, image, nil)
        return CGImageDestinationFinalize(sink)
    }
}

// One shader, camera and color pipeline for live drawables and offline images.
// Each slot remains exclusively owned until its command buffer completes.
private final class PressureRenderer {
    static let format: MTLPixelFormat = .bgra8Unorm_srgb
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let textures: [MTLTexture]

    init(_ gpu: MTLDevice, slots: Int) throws {
        guard let q = gpu.makeCommandQueue(),
              let url = Bundle.module.url(forResource: "Optics", withExtension: "metal")
        else { throw BusError("The Metal device, queue or Optics.metal resource is missing") }
        let source = try String(contentsOf: url, encoding: .utf8)
        let library = try gpu.makeLibrary(source: source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Signed pressure volume"
        descriptor.vertexFunction = library.makeFunction(name: "volumeVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "volumePixel")
        descriptor.colorAttachments[0].pixelFormat = Self.format
        pipeline = try gpu.makeRenderPipelineState(descriptor: descriptor)
        let volume = MTLTextureDescriptor()
        volume.textureType = .type3D
        volume.pixelFormat = .r32Float
        volume.width = 48
        volume.height = 48
        volume.depth = 72
        volume.storageMode = .shared
        volume.usage = .shaderRead
        textures = try (0..<slots).map { _ in
            guard let field = gpu.makeTexture(descriptor: volume) else {
                throw BusError("Cannot allocate FP32 volume")
            }
            return field
        }
        queue = q
    }

    func encode(_ frame: ViewerFrame, slot: Int, target dest: MTLTexture,
                lens: Lens) throws -> MTLCommandBuffer {
        guard frame.pressure.count == 48*48*72,
              let command = queue.makeCommandBuffer()
        else { throw BusError("Invalid field dimensions or Metal queue failure") }
        let texture = textures[slot]
        frame.pressure.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake3D(0,0,0,48,48,72), mipmapLevel: 0, slice: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: 48*4, bytesPerImage: 48*48*4)
        }
        var parameters = lens
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = dest
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw BusError("Cannot encode an acoustic field") }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentBytes(&parameters, length: MemoryLayout<Lens>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return command
    }
}

/// Serial offline export. This has no dependency on a screen or window and
/// does not contribute samples to the presented-frame counters.
final class FrameExporter {
    private let folder: URL
    private let renderer: PressureRenderer
    private let target: MTLTexture

    init(device: MTLDevice, folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        renderer = try PressureRenderer(device, slots: 1)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: PressureRenderer.format,
                                                           width: 1920, height: 1080, mipmapped: false)
        desc.storageMode = .private
        desc.usage = .renderTarget
        guard let image = device.makeTexture(descriptor: desc) else {
            throw BusError("Cannot allocate the 1080p export target")
        }
        target = image
    }

    /// With no index the same 1080p pass runs without image readback.
    @discardableResult
    func save(_ frame: ViewerFrame, index: Int? = nil) throws -> Double {
        if let index, !(1...6).contains(index) { throw BusError("Expected a frame index from 1 to 6") }
        return try autoreleasepool {
            let lens = Lens(scene: frame, width: target.width, height: target.height,
                            yaw: Lens.defaultYaw, pitch: Lens.defaultPitch,
                            distance: Lens.defaultDistance, gain: Float(Lens.defaultGain))
            let command = try renderer.encode(frame, slot: 0, target: target, lens: lens)
            let image = try index.map { try Capture(command, from: target, folder: folder, index: $0) }
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else {
                throw command.error ?? BusError("Offscreen rendering failed")
            }
            if let image, !image.save() { throw BusError("Cannot save \(image.url.lastPathComponent)") }
            return (command.gpuEndTime - command.gpuStartTime)*1000
        }
    }
}

@MainActor private final class Console: NSObject, NSWindowDelegate, NSApplicationDelegate {
    let feed: ViewerFeed
    let window: NSWindow
    let board: Dashboard
    private let renderer: PressureRenderer
    let captureDirectory: URL?
    private var surface: CAMetalLayer!
    private var link: CADisplayLink?
    private var timer: Timer?
    private var inUse = [false, false, false]
    private var lastPresented: UInt64 = 0
    private var lastSent: UInt64 = 0
    private var lastLens: Lens?
    private var tickTime = 0.0
    private var trace = 0.0
    private var yaw = Lens.defaultYaw
    private var pitch = Lens.defaultPitch
    private var distance = Lens.defaultDistance
    private var rotating = false
    private var dirty = true
    private var gesture: (start: NSPoint, sphere: Bool, pulse: Point3, delta: Point3)?
    private var moved = false
    private var stopping = false
    private var finishTime: Double?
    private var saved = [UInt64]()
    private var pendingCaptures = 0
    private(set) var problem: String?

    init(_ feed: ViewerFeed) throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw BusError("No Metal device") }
        renderer = try PressureRenderer(gpu, slots: 3)
        self.feed = feed
        if ProcessInfo.processInfo.environment["FABRIC_CAPTURE"] == "1" {
            guard let folder = feed.output, feed.total >= 6 else {
                throw BusError("Capture requires an output folder and at least six steps")
            }
            captureDirectory = folder
        } else {
            captureDirectory = nil
        }
        let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 840)
        let rect = NSRect(x: 0, y: 0, width: min(1230, visible.width * 0.94),
                          height: min(865, visible.height * 0.91))
        board = Dashboard(frame: rect)
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Fluxwake Fabric  —  Acoustic field"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 820, height: 530)
        window.delegate = self
        window.contentView = board
        board.configure(self, feed: feed)
        board.layoutSubtreeIfNeeded()
        guard let metal = board.viewport.layer as? CAMetalLayer else { throw BusError("Missing display surface") }
        surface = metal
        metal.device = gpu
        metal.pixelFormat = PressureRenderer.format
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.framebufferOnly = captureDirectory == nil
        metal.displaySyncEnabled = true
        metal.presentsWithTransaction = false
        metal.maximumDrawableCount = 3
    }

    func start() {
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Fluxwake Fabric", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let first = NSMenuItem()
        menu.addItem(first)
        first.submenu = appMenu
        let windows = NSMenu(title: "Window")
        windows.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let full = windows.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.command, .control]
        let second = NSMenuItem()
        menu.addItem(second)
        second.submenu = windows
        NSApp.mainMenu = menu
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(board.viewport)
        NSApp.activate()
        resize()
        let display = board.viewport.displayLink(target: self, selector: #selector(drawTick(_:)))
        display.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        display.add(to: .main, forMode: .common)
        link = display
        let status = Timer(timeInterval: 0.10, target: self, selector: #selector(poll), userInfo: nil, repeats: true)
        RunLoop.main.add(status, forMode: .common)
        timer = status
    }

    private func resize() {
        let size = board.viewport.convertToBacking(board.viewport.bounds).size
        guard size.width > 0, size.height > 0, size != surface.drawableSize else { return }
        surface.drawableSize = size
        dirty = true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requestStop()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        requestStop()
        return .terminateCancel
    }

    private func requestStop(_ cause: String? = nil) {
        if let cause, problem == nil { problem = cause }
        guard !stopping else { return }
        stopping = true
        feed.send(.quit)
    }

    @objc private func poll() {
        let frame = feed.latest()
        board.update(frame, gpu: trace, stopping: stopping)
        guard feed.isFinished else { return }
        let now = CACurrentMediaTime()
        if finishTime == nil { finishTime = now }
        if feed.failure == nil, problem == nil, let last = feed.latest(), lastPresented < last.step {
            if now - (finishTime ?? now) < 6 { return }
            requestStop("The final field was never presented")
        }
        guard pendingCaptures == 0, !inUse.contains(true) else { return }
        timer?.invalidate()
        timer = nil
        link?.invalidate()
        link = nil
        if let folder = captureDirectory {
            do {
                try JSONEncoder().encode(saved).write(to: folder.appendingPathComponent("capture-steps.json"), options: .atomic)
            } catch { requestStop(error.localizedDescription) }
            if saved.count != 6 { requestStop("Only \(saved.count) distinct snapshots reached the capture schedule") }
        }
        window.orderOut(nil)
        NSApp.stop(nil)
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                          timestamp: now, windowNumber: 0, context: nil,
                                          subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(event, atStart: true)
        }
    }

    @objc func pause() { feed.send(.togglePause) }
    @objc func spin() {
        rotating.toggle()
        board.orbit.title = rotating ? "Stop orbit" : "Orbit"
    }
    @objc func reset() {
        yaw = Lens.defaultYaw
        pitch = Lens.defaultPitch
        distance = Lens.defaultDistance
        if rotating { spin() }
        board.gainSlider.doubleValue = Lens.defaultGain
        dirty = true
        feed.send(.reset)
    }
    @objc func adjust() { dirty = true }
    func exposure(_ multiplier: Double) {
        board.gainSlider.doubleValue = max(0.35, min(8, board.gainSlider.doubleValue * multiplier))
        dirty = true
    }
    func zoom(_ amount: Float) {
        distance = min(10, max(3.2, distance * exp(-amount)))
        dirty = true
    }
    func orbit(_ event: NSEvent) {
        if rotating { spin() }
        yaw -= Float(event.deltaX) * 0.006
        pitch = min(1.28, max(0.08, pitch + Float(event.deltaY)*0.006))
        dirty = true
    }
    func press(_ location: NSPoint) {
        if rotating { spin() }
        guard let p = lastLens?.pick(location, in: board.viewport.bounds.size),
              let frame = feed.latest() else { return }
        moved = false
        gesture = (location, p.hit, p.center, frame.sphere - p.center)
    }
    func drag(_ location: NSPoint, event: NSEvent) {
        guard let g = gesture else { return }
        if hypot(location.x-g.start.x, location.y-g.start.y) > 3 { moved = true }
        guard moved else { return }
        if !g.sphere { orbit(event); return }
        guard let p = lastLens?.pick(location, in: board.viewport.bounds.size),
              let frame = feed.latest() else { return }
        let edge = Point3(1,1,Float(2)/3) * frame.radius
        feed.send(.move(simd_clamp(p.center + g.delta, edge, Point3(repeating: 1) - edge)))
    }
    func lift() {
        defer { gesture = nil }
        guard let g = gesture, !g.sphere, !moved, min(g.pulse.x, g.pulse.y, g.pulse.z) >= 0,
              max(g.pulse.x, g.pulse.y, g.pulse.z) <= 1 else { return }
        feed.send(.pulse(g.pulse))
    }

    @objc func drawTick(_ display: CADisplayLink) {
        defer { resize() }
        let now = display.targetTimestamp
        let dt = min(0.1, max(0, now - tickTime))
        tickTime = now
        guard let scene = feed.latest(), problem == nil, feed.failure == nil else { return }
        if rotating && !feed.isFinished {
            yaw += Float(dt)*0.23
            dirty = true
        }
        guard (dirty || scene.step != lastSent), let slot = inUse.firstIndex(of: false) else { return }
        do {
            if let drawable = surface.nextDrawable() { try draw(scene, slot: slot, drawable: drawable) }
        } catch {
            requestStop(error.localizedDescription)
        }
    }

    private func draw(_ frame: ViewerFrame, slot: Int, drawable: CAMetalDrawable) throws {
        let dest = drawable.texture
        let lens = Lens(scene: frame, width: dest.width, height: dest.height, yaw: yaw, pitch: pitch,
                        distance: distance, gain: board.gainSlider.floatValue)
        let command = try renderer.encode(frame, slot: slot, target: dest, lens: lens)
        let step = frame.step
        let shot: Capture?
        if let folder = captureDirectory, (saved.count < 6),
           (step > (saved.last ?? 0)), step >= UInt64(1 + saved.count * (feed.total - 1) / 5) {
            shot = try Capture(command, from: dest, folder: folder, index: saved.count + 1)
            pendingCaptures += 1
            saved.append(step)
        } else {
            shot = nil
        }
        lastLens = lens
        lastSent = step
        inUse[slot] = true
        dirty = false
        let feed = self.feed
        drawable.addPresentedHandler { [weak self] d in
            let time = d.presentedTime
            guard time > 0 else { return }
            feed.didPresent(step, time)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lastPresented = max(self.lastPresented, step)
            }
        }
        command.addCompletedHandler { [weak self] cb in
            let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1_000
            let success = cb.status == .completed && cb.error == nil
            if success && ms > 0 { feed.didRender(step, ms) }
            let reason = cb.error?.localizedDescription
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inUse[slot] = false
                self.trace = ms
                if !success { self.requestStop(reason ?? "Metal command failed") }
            }
            if let shot {
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let written = success && shot.save()
                    DispatchQueue.main.async { [weak self] in
                        self?.pendingCaptures -= 1
                        if !written { self?.requestStop("PNG export failed") }
                    }
                }
            }
        }
        command.present(drawable)
        command.commit()
    }
}

@MainActor enum FluidViewer {
    static func run(_ feed: ViewerFeed) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let owner = try Console(feed)
        app.delegate = owner
        owner.start()
        feed.start()
        app.run()
        app.delegate = nil
        if let failure = feed.failure ?? owner.problem { throw BusError(failure) }
    }
}
