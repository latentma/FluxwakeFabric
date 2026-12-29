import Foundation
import Metal
import MetalCore
import ClusterMemoryBus

/// Probes use page-aligned CPU memory. A live solver always allocates its
/// registered transport pages from the same Metal device as its kernels.
final class Page: PageRegion {
    private let shared: SharedPages?
    let address: UnsafeMutableRawPointer
    let capacity = Edge.capacity
    var buffer: MTLBuffer { shared!.buffer }
    init(_ device: MTLDevice?) throws {
        if let device {
            let page = try SharedPages(device:device,length:Edge.capacity)
            shared = page
            address = page.address
        } else {
            shared = nil
            address = .allocate(byteCount:Edge.capacity,alignment:Int(getpagesize()))
            address.initializeMemory(as:UInt8.self,repeating:0,count:Edge.capacity)
        }
    }
    deinit { if shared == nil { address.deallocate() } }
}

/// The solver is the sole owner. Only different links may execute concurrently.
/// Pools are local indices. Outbound plane, inbound plane, preview/snapshot, control.
final class Edge: @unchecked Sendable {
    let pages: [Page]
    static let capacity = 1 << 20
    let peer: Int
    private let channel: any ShardChannel

    init(_ cfg: Config, _ device: MTLDevice?, _ id: Int, _ addr: (String,String,UInt16)) throws {
        peer = id
        pages = try (0..<4).map { _ in try Page(device) }
        let lower = cfg.rank < id
        if cfg.transport == "rdma" {
            channel = try ThunderboltChannel(master:lower,reverse:true,host:addr.1,local:addr.0,
                port:addr.2,bytes:Self.capacity,rounds:1,timeoutMS:30_000,regions:pages)
        } else {
            channel = try TCPChannel(master:lower,reverse:true,host:addr.1,local:addr.0,
                port:addr.2,bytes:Self.capacity,rounds:1,timeoutMS:30_000,regions:pages)
        }
        let descriptor: [UInt32] = [0x46464c32,UInt32(cfg.nodes),UInt32(cfg.size),UInt32(cfg.steps),
            UInt32(truncatingIfNeeded:cfg.session),UInt32(cfg.session>>32),
            UInt32(min(id,cfg.rank)),UInt32(max(id,cfg.rank)),cfg.verify ? 1:0,cfg.mask,cfg.probe ? 1:0]
        for tx in [lower,!lower] {
            if tx { try send(descriptor) }
            else if try receive(descriptor.count) != descriptor { throw BusError("Mesh configuration mismatch") }
        }
    }

    func exchange(_ slot: Int, _ n: Int, _ phase: UInt32, _ tx: Bool) throws {
        if let t = channel as? ThunderboltChannel {
            _ = try t.slice(pool:slot,length:n,phase:phase,sending:tx)
        } else if let t = channel as? TCPChannel {
            _ = try t.slice(pool:slot,length:n,phase:phase,sending:tx)
        } else { throw BusError("Missing transport") }
    }

    func send(_ words: [UInt32]) throws {
        words.withUnsafeBytes { pages[3].address.copyMemory(from:$0.baseAddress!,byteCount:$0.count) }
        try exchange(3,words.count*4,1,true)
    }
    func receive(_ n: Int) throws -> [UInt32] {
        try exchange(3,n*4,1,false)
        return Array(UnsafeBufferPointer(start:pages[3].address.assumingMemoryBound(to:UInt32.self),count:n))
    }
}

private final class Failure: @unchecked Sendable {
    private let lock = NSLock()
    private var issue: Error?
    func record(_ err: Error) { lock.withLock { if issue == nil { issue = err } } }
    func check() throws { if let err = lock.withLock({ issue }) { throw err } }
}

final class Mesh {
    let config: Config
    let edges: [Int:Edge]
    let preview: Page
    let low, high, next, previous: Page
    init(_ c: Config, _ device: MTLDevice?) throws {
        config = c
        var map = [Int:Edge]()
        let addresses = try c.endpoints()
        for i in addresses.keys.sorted() { map[i] = try Edge(c,device,i,addresses[i]!) }
        edges = map
        let fallback = try Page(device)
        low = (map[c.previous] ?? map[0])?.pages[0] ?? fallback
        high = (map[c.next] ?? map[0])?.pages[0] ?? fallback
        next = (map[c.next] ?? map[0])?.pages[1] ?? fallback
        previous = (map[c.previous] ?? map[0])?.pages[1] ?? fallback
        preview = try map[0]?.pages[2] ?? Page(device)
    }

    private func parallel(_ action: @escaping @Sendable (Edge) throws -> Void) throws {
        let group = Array(edges.values)
        if group.count <= 1 { if let edge = group.first { try action(edge) }; return }
        let fail = Failure()
        DispatchQueue.concurrentPerform(iterations:group.count) { i in
            do { try action(group[i]) } catch { fail.record(error) }
        }
        try fail.check()
    }

    func control(_ d: Directive, _ tick: UInt64) throws -> Directive {
        if let host = edges[0] { return try Directive.decode(host.receive(9),tick) }
        guard d.valid else { throw BusError("Invalid interaction") }
        let words = d.words(tick)
        try parallel { try $0.send(words) }
        return d
    }

    func halo(pressure: Bool) throws {
        let c = config
        if c.nodes == 1 { return }
        let bytes = c.size*c.size*4
        let to = pressure ? c.previous : c.next
        let from = pressure ? c.next : c.previous
        let phase: UInt32 = pressure ? 2:3
        try parallel { e in
            if c.nodes == 2 {
                for send in [c.rank == 0,c.rank != 0] { try e.exchange(send ? 0:1,bytes,phase,send) }
            } else if e.peer == to || e.peer == from {
                let send = e.peer == to
                try e.exchange(send ? 0:1,bytes,phase,send)
            }
        }
        // Each missing worker-to-worker edge costs two additional transfers.
        // Both direct phases finish before slot 2 is borrowed as relay storage.
        for left in c.relayed {
            let source = pressure ? left+1 : left
            let target = pressure ? left : left+1
            let tag = UInt32(10 + 2*left + (pressure ? 0:1))
            if c.rank == source {
                try edges[0]!.exchange(0,bytes,tag,true)
            } else if c.rank == target {
                try edges[0]!.exchange(1,bytes,tag,false)
            } else if c.rank == 0 {
                let a = edges[source]!, b = edges[target]!
                try a.exchange(2,bytes,tag,false)
                b.pages[2].address.copyMemory(from:a.pages[2].address,byteCount:bytes)
                try b.exchange(2,bytes,tag,true)
            }
        }
    }

    func collect(_ step: UInt64, _ ms: Double) throws -> ([Float],[Double]) {
        let n = config.samples
        let offset = n*4
        if let host = edges[0] {
            preview.address.storeBytes(of:step,toByteOffset:offset,as:UInt64.self)
            preview.address.storeBytes(of:ms,toByteOffset:offset+8,as:Double.self)
            try host.exchange(2,offset+16,4,true)
            return ([],[])
        }
        try parallel { try $0.exchange(2,offset+16,4,false) }
        var data = [Float](), times = [ms]
        data.reserveCapacity(n*config.nodes)
        for i in 0..<config.nodes {
            let a = (edges[i]?.pages[2] ?? preview).address
            if i > 0 {
                let time = a.load(fromByteOffset:offset+8,as:Double.self)
                guard a.load(fromByteOffset:offset,as:UInt64.self) == step, time.isFinite, time >= 0
                else { throw BusError("Out-of-order volume or invalid GPU time") }
                times.append(time)
            }
            data.append(contentsOf:UnsafeBufferPointer(start:a.assumingMemoryBound(to:Float.self),count:n))
        }
        return (data,times)
    }

    // Full state only crosses the wire at a requested checkpoint or validation.
    func snapshot(_ data: inout Data, loading: Bool) throws {
        let size = config.cells*16
        let host = config.rank == 0
        if host && !loading { data.count = size*config.nodes }
        if !host && loading { data.count = size }
        guard data.count == (host ? size*config.nodes:size) else { throw BusError("Wrong snapshot length") }
        let send = host == loading
        for id in edges.keys.sorted() where host || id == 0 {
            let link = edges[id]!
            let ptr = link.pages[2].address
            for pos in stride(from:0,to:size,by:Edge.capacity) {
                let at = pos + size*id, n = min(size-pos,Edge.capacity)
                if send { data.withUnsafeBytes { ptr.copyMemory(from:$0.baseAddress!+at,byteCount:n) } }
                try link.exchange(2,n,loading ? 5:6,send)
                if !send { data.withUnsafeMutableBytes { ($0.baseAddress!+at).copyMemory(from:ptr,byteCount:n) } }
            }
        }
    }
}
