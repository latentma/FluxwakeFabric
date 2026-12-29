import Foundation
import ClusterMemoryBus

struct Config: Sendable {
    var rank = 0, nodes = 1, port = 9750, size = 192, steps = 600
    var hz = -1, checkpoint = 0
    var session: UInt64 = 0
    var transport = "tcp", links = ""
    var verify = false, scripted = false, headless = false, interactive = false
    var probe = false, export = false, trace = false
    var mask: UInt32 = 0
    var output: URL?, resume: URL?
    var display: Bool { rank == 0 && !headless }
    var depth: Int { size * 3 / 2 / nodes }
    var cells: Int { size * size * depth }
    var samples: Int { 48 * 48 * 72 / nodes }
    var previous: Int { (rank + nodes - 1) % nodes }
    var next: Int { (rank + 1) % nodes }
    static let pairs = [(0,1),(0,2),(1,2),(0,3),(1,3),(2,3)]
    static let help = """
    fabric-fluid [--size 192] [--steps 600] [--headless] [--hz 60] [--interactive]
      [--probe] [--verify] [--scripted] [--export-frames | --trace] [--output DIR] [--checkpoint-every N] [--resume FILE]
      [--nodes 2 --rank 0 --transport rdma --port 9750 --session N --links '0-1=IP,IP']
    Or use Tools/fabric demo fluid for trusted-link discovery.
    """
    init(_ args: [String]) throws {
        var seen = Set<String>()
        var it = args.makeIterator()
        while let key = it.next() {
            guard seen.insert(key).inserted else { throw BusError("Duplicate \(key)") }
            func value() throws -> String {
                guard let x = it.next(), !x.isEmpty, !x.hasPrefix("--") else { throw BusError("Missing value for \(key)") }
                return x
            }
            func number() throws -> Int {
                guard let x = Int(try value()), x >= 0 else { throw BusError("Invalid \(key)") }
                return x
            }
            switch key {
            case "--rank": rank = try number()
            case "--nodes": nodes = try number()
            case "--port": port = try number()
            case "--size": size = try number()
            case "--steps": steps = try number()
            case "--hz": hz = try number()
            case "--checkpoint-every": checkpoint = try number()
            case "--transport": transport = try value()
            case "--links": links = try value()
            case "--session": session = UInt64(try value()) ?? 0
            case "--output": output = URL(fileURLWithPath: try value(),isDirectory:true)
            case "--resume": resume = URL(fileURLWithPath: try value())
            case "--scripted": scripted = true
            case "--verify": verify = true
            case "--interactive": interactive = true
            case "--probe": probe = true
            case "--trace": trace = true
            case "--export-frames": export = true
            case "--headless": headless = true
            default: throw BusError("Unknown option \(key)\n" + Config.help)
            }
        }
        guard (1...4).contains(nodes), rank < nodes, (1024...65529).contains(port),
              (48...384).contains(size), size % 48 == 0, steps <= 5_400_000, hz <= 240,
              steps > 0 || interactive || rank > 0,
              ["tcp","rdma"].contains(transport), nodes == 1 || session > 0,
              rank > 0 || checkpoint == 0 || output != nil
        else { throw BusError("Invalid grid, clock or topology\n" + Config.help) }
        if hz == -1 { hz = display ? 60 : 0 }
        if probe { size = 48; steps = 8; headless = true }
        guard !trace || (headless && rank == 0 && !export && output != nil && !probe)
        else { throw BusError("Trace requires a headless controller, an output folder and no frame export") }
        guard !export || (headless && rank == 0 && output != nil && steps >= 6 && !probe)
        else { throw BusError("Frame export needs a headless controller, output folder and six or more steps") }
        let specs = Set(links.split(separator:";").map { $0.prefix(3) })
        for (i, pair) in Self.pairs.enumerated() where specs.contains("\(pair.0)-\(pair.1)") {
            mask |= 1 << i
        }
        _ = try endpoints()
    }

    func connected(_ a: Int, _ b: Int) -> Bool {
        guard let i = Self.pairs.firstIndex(where:{ $0.0 == min(a,b) && $0.1 == max(a,b) }) else { return false }
        return mask & (1 << i) != 0
    }
    var relayed: [Int] {
        guard nodes > 2 else { return [] }
        return (1..<(nodes-1)).filter { !connected($0,$0+1) }
    }
    var route: String { nodes == 1 ? "local" : (relayed.isEmpty ? "direct":"relay") }

    func endpoints() throws -> [Int: (String,String,UInt16)] {
        var result = [Int:(String,String,UInt16)](), used = Set<Int>()
        for spec in links.split(separator:";",omittingEmptySubsequences:true) {
            let a = spec.split(separator:"=",omittingEmptySubsequences:false)
            guard a.count == 2, let i = Self.pairs.firstIndex(where:{ a[0] == "\($0.0)-\($0.1)" }),
                  Self.pairs[i].1 < nodes, used.insert(i).inserted else { throw BusError("Unexpected link") }
            let ip = a[1].split(separator:",").map(String.init)
            var addr = in_addr()
            guard ip.count == 2, (ip[0] != ip[1] || (transport == "tcp" && (nodes == 2 || probe) && ip[0] == "127.0.0.1")), ip.allSatisfy({ inet_pton(AF_INET,$0,&addr) == 1 && addr.s_addr != 0 })
            else { throw BusError("Expected a pair of distinct IPv4 addresses") }
            let (lo,hi) = Self.pairs[i]
            if rank == lo { result[hi] = (ip[0],ip[1],UInt16(port+i)) }
            if rank == hi { result[lo] = (ip[1],ip[0],UInt16(port+i)) }
        }
        for (i,pair) in Self.pairs.enumerated() where pair.0 == 0 && pair.1 < nodes {
            guard used.contains(i) else { throw BusError("Each worker needs a direct controller link") }
        }
        return result
    }
}

struct Directive: Equatable, Sendable {
    var ball = SIMD3<Float>(repeating:0.5)
    var source = SIMD3<Float>.zero
    var bits: UInt32 = 0
    static let reset: UInt32 = 1, move: UInt32 = 2, pulse: UInt32 = 4
    static let idle: UInt32 = 8, stop: UInt32 = 16, save: UInt32 = 32, load: UInt32 = 64
    func has(_ flag: UInt32) -> Bool { bits & flag != 0 }

    var valid: Bool {
        let a = [ball.x,ball.y,ball.z,source.x,source.y,source.z]
        return bits < 128 && a.allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
    func words(_ tick: UInt64) -> [UInt32] {
        [UInt32(truncatingIfNeeded:tick), UInt32(tick>>32),bits,ball.x.bitPattern,ball.y.bitPattern,
         ball.z.bitPattern,source.x.bitPattern,source.y.bitPattern,source.z.bitPattern]
    }
    static func decode(_ w: [UInt32], _ tick: UInt64) throws -> Directive {
        guard w.count == 9, w[0] == UInt32(truncatingIfNeeded:tick), w[1] == UInt32(tick>>32)
        else { throw BusError("Out-of-order step") }
        let f = w.map { Float(bitPattern:$0) }
        let d = Directive(ball:SIMD3(f[3],f[4],f[5]),source:SIMD3(f[6],f[7],f[8]),bits:w[2])
        guard d.valid else { throw BusError("Malformed control record") }
        return d
    }
}
