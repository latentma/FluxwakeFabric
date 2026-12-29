import Foundation
import Metal
import ClusterMemoryBus
import CryptoKit

/// Quadratic invariant of staggered leapfrog, evaluated in Double in global order.
/// The pressure integral is normalized by its initial L1 norm, even for near-zero DC.
struct Budget {
    var integral = 0.0, norm = 0.0, energy = 0.0
    init(_ data: Data, n: Int) throws {
        let plane = n*n, count = plane*(n*3/2)
        guard data.count == count*16 else { throw BusError("Unexpected field shape") }
        try data.withUnsafeBytes { raw in
            let a = raw.bindMemory(to:Float.self)
            for j in 0..<count {
                let i = 4*j
                let p = Double(a[i]), x = Double(a[i+1]), y = Double(a[i+2]), z = Double(a[i+3])
                let l = Double(a[i+(j%n == 0 ? n*4:0)-3])
                let b = Double(a[i+(j%plane<n ? plane*4:0)-4*n+2])
                let t = Double(a[i+(j<plane ? count*4:0)-4*plane+3])
                let divergence = (x-l)+(y-b)+(z-t)
                integral += p
                norm += abs(p)
                energy += p * (p + Double(Float(0.36))*divergence) + x*x+y*y+z*z
            }
            guard energy.isFinite, norm.isFinite else { throw BusError("Non-finite field") }
        }
    }
}

enum Audit {
    static func validate(_ config: Config, _ device: MTLDevice, _ start: Checkpoint?,
                         _ events: [Int:Directive], _ count: Int, _ measured: Data) throws {
        var c = config
        c.nodes = 1
        c.links = ""
        let reference = try Wave(c,device)
        if let start {
            try reference.unpack(start.data)
            try reference.prepare(Directive(ball:start.ball,bits:Directive.load))
        } else { try reference.prepare(Directive(bits:Directive.reset)) }
        let initial = try Budget(reference.pack(),n:c.size)
        for index in 0..<count {
            _ = try autoreleasepool { try reference.advance(events[index] ?? Directive()) }
        }
        let limit = 2e-5
        let result = try Budget(measured,n:c.size)
        let expected = reference.pack()
        guard expected == measured else {
            let first = zip(expected,measured).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? -1
            throw BusError("Mismatch against one-domain reference at byte \(first)")
        }
        let sha = SHA256.hash(data:measured).map { String(format:"%02x",$0) }.joined()
        print("LAB_VERIFY bytes=\(measured.count) mismatches=0 interfaces=\(config.nodes == 1 ? 0:config.nodes) sha256=\(sha)")
        if events.isEmpty {
            let drift = abs(result.integral-initial.integral)/max(initial.norm,1e-30)
            let error = abs(result.energy-initial.energy)/max(abs(initial.energy),1e-30)
            print("LAB_BUDGET pressure_drift=\(drift) energy_drift=\(error)")
            guard drift <= limit, error <= limit else { throw BusError("Closed-system invariant drift") }
        } else {
            print("LAB_BUDGET driven=1 events=\(events.count) conservation_test=skipped")
        }
    }
}
