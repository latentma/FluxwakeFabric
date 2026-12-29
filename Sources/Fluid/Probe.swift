import Foundation
import ClusterMemoryBus

/// No GPU work. Exercise the selected transport, both halo directions and
/// gathering in exactly the same graph and order used by the live solver.
enum Probe {
    static func run(_ c: Config) throws {
        let mesh = try Mesh(c,nil)
        let n = c.size*c.size
        func fill(_ page: Page, _ count: Int, _ key: Int) {
            let p = page.address.assumingMemoryBound(to:Float.self)
            for i in 0..<count { p[i] = Float(i+key*100_000) }
        }
        func check(_ page: Page, _ count: Int, _ key: Int) throws {
            let p = page.address.assumingMemoryBound(to:Float.self)
            for i in 0..<count where p[i] != Float(i+key*100_000) {
                throw BusError("Probe mismatch at word \(i)")
            }
        }
        for id in mesh.edges.keys.sorted() {
            let e = mesh.edges[id]!
            for send in [c.rank < id,c.rank > id] {
                if send { fill(e.pages[0],n,c.rank) }
                try e.exchange(send ? 0:1,n*4,41,send)
                if !send { try check(e.pages[1],n,id) }
            }
            print("LAB_EDGE rank=\(c.rank) peer=\(id) transport=\(c.transport) bidirectional=verified")
        }
        for tick in 1...8 {
            let seq = UInt64(tick)
            _ = try mesh.control(Directive(),seq)
            for pressure in [true,false] where c.nodes > 1 {
                let index = 8*tick + (pressure ? 0:4)
                fill(pressure ? mesh.low:mesh.high,n,index+c.rank)
                try mesh.halo(pressure:pressure)
                try check(pressure ? mesh.next:mesh.previous,n,index+(pressure ? c.next:c.previous))
            }
            fill(mesh.preview,c.samples,8*tick+c.rank)
            let (image,_) = try mesh.collect(seq,0)
            for (i,value) in image.enumerated() where value != Float(i%c.samples+(8*tick+i/c.samples)*100_000) {
                throw BusError("Probe preview mismatch at word \(i)")
            }
        }
        print("LAB_PASS rank=\(c.rank) nodes=\(c.nodes) route=\(c.route) rounds=8 gpu=off")
    }
}
