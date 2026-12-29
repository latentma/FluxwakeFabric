import Foundation
import XCTest
@testable import Fluid

final class FluidTests: XCTestCase {
    func testMeshShapeAndPortOrder() throws {
        let spec = "0-1=192.0.2.1,192.0.2.2;0-2=192.0.2.3,192.0.2.4;1-2=192.0.2.5,192.0.2.6"
        let base = ["--nodes","3","--rank","2","--session","5","--links",spec]
        let c = try Config(base)
        XCTAssertEqual(c.previous,1)
        XCTAssertEqual(c.next,0)
        XCTAssertEqual(c.depth,96)
        XCTAssertEqual(try c.endpoints()[0]?.2,9751)
        XCTAssertEqual(try c.endpoints()[1]?.0,"192.0.2.6")
        XCTAssertThrowsError(try Config(Array(base.dropLast()) + [spec + ";0-1=192.0.2.1,192.0.2.2"]))
        XCTAssertThrowsError(try Config(Array(base.dropLast()) + ["0-1=192.0.2.1,192.0.2.2"]))
        for extra in [["--size","175"],["--size","432"],["--port","65535"],["--session","0"]] {
            XCTAssertThrowsError(try Config(base+extra))
        }
        XCTAssertThrowsError(try Config(["--checkpoint-every","50"]))
        XCTAssertThrowsError(try Config(["--steps","0"]))
    }

    func testDirectiveSequenceAndValidation() throws {
        let d = Directive(ball:SIMD3(0.5,0.4,0.2),source:SIMD3(0.1,0.5,0.3),bits:Directive.move|Directive.pulse)
        let w = d.words(1<<34)
        XCTAssertEqual(try Directive.decode(w,1<<34),d)
        XCTAssertThrowsError(try Directive.decode(w,0))
        for i in [2,3,6] {
            var broken = w
            broken[i] = Float.nan.bitPattern
            XCTAssertThrowsError(try Directive.decode(broken,1<<34))
        }
    }

    func testUniformFieldInvariant() throws {
        var state = [Float](repeating:0,count:12*4)
        for j in 0..<12 { state[j*4] = -2 }
        let totals = try Budget(state.withUnsafeBytes {Data($0)},n:2)
        XCTAssertEqual(totals.energy,48)
        XCTAssertEqual(totals.norm,24)
        XCTAssertEqual(totals.integral,-24)
        state[47] = .infinity
        XCTAssertThrowsError(try Budget(state.withUnsafeBytes {Data($0)},n:2))
    }
}
