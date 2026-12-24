import XCTest
@testable import ScanCore

final class MeshTests: XCTestCase {
    let box = Mesh.box(Bounds(min: Vec3(-0.5, 0, -1), max: Vec3(0.5, 2, 1)))

    func testBox() {
        XCTAssertTrue(box.isClosed)
        XCTAssertEqual(box.volume, 4, accuracy: 1e-5)
        XCTAssertEqual(box.area, 16, accuracy: 1e-5)
    }

    func testEveryCubeCaseIsConsistent() {
        // Random fields hit all 256 cases, the ambiguous ones included: inside the grid no edge may be left without a partner.
        for s in 0..<6 {
            var seed = SplitMix(s: UInt64(s))
            let n = 9, f = (0..<(n * n * n)).map { i -> Bool in
                let x = i % n, y = i / n % n, z = i / n / n
                return x > 0 && y > 0 && z > 0 && x < n - 1 && y < n - 1 && z < n - 1 && Bool.random(using: &seed)
            }
            var edges: [SIMD2<Int>: Int] = [:], triangles = 0
            for z in 0..<(n - 1) { for y in 0..<(n - 1) { for x in 0..<(n - 1) {
                var mask = 0
                func at(_ c: Int) -> Int { (x + (c & 1)) + n * ((y + (c >> 1 & 1)) + n * (z + (c >> 2 & 1))) }
                for c in 0..<8 where f[at(c)] { mask |= 1 << c }
                let t = Cubes.triangles[mask].map { e in at(Cubes.ends[Int(e)].0) * 3 + Cubes.axis[Int(e)] }
                for i in stride(from: 0, to: t.count, by: 3) { triangles += 1; for k in 0..<3 { let a = t[i + k], b = t[i + (k + 1) % 3]; edges[a < b ? SIMD2(a, b) : SIMD2(b, a), default: 0] += a < b ? 1 : -1 } }
            } } }
            XCTAssertGreaterThan(triangles, 500)
            XCTAssertTrue(edges.values.allSatisfy { $0 == 0 })
        }
    }

    func testCutAndLid() {
        var m = box.cut(.y, at: 0.5, keepAbove: true)
        XCTAssertFalse(m.isClosed)
        XCTAssertEqual(m.closeOpenings(), 1)
        XCTAssertTrue(m.isClosed)
        XCTAssertEqual(m.volume, 3, accuracy: 1e-4)
        var low = box.cut(.y, at: 0.5, keepAbove: false)
        low.closeOpenings()
        XCTAssertEqual(low.volume, 1, accuracy: 1e-4)
    }

    func testLidOnAnLShape() {
        let l = [Vec3(0, 0, 0), Vec3(3, 0, 0), Vec3(3, 1, 0), Vec3(1, 1, 0), Vec3(1, 3, 0), Vec3(0, 3, 0)]
        let t = Mesh.earClip(l, normal: Vec3(0, 0, 1))!
        XCTAssertEqual(Mesh(positions: l, indices: t.map(UInt32.init)).area, 5, accuracy: 1e-5)
        XCTAssertEqual(t.count, 12)
    }

    func testWideOpeningsCanStay() {
        var m = box.cut(.y, at: 0.5, keepAbove: true)
        XCTAssertEqual(m.closeOpenings(widest: 1), 0)
    }

    func testShellClosesAnOpenWall() {
        let wall = Mesh(positions: [Vec3(0, 0, 0), Vec3(2, 0, 0), Vec3(2, 1, 0), Vec3(0, 1, 0)], indices: [0, 1, 2, 0, 2, 3])
        let s = wall.shell(thickness: 0.1)
        XCTAssertTrue(s.isClosed)
        XCTAssertEqual(s.volume, 0.2, accuracy: 1e-5)
    }

    func testSection() {
        let s = box.section(.top, at: 1)
        XCTAssertEqual(s.count, 1)
        XCTAssertTrue(s[0].closed)
        XCTAssertEqual(s[0].simplified(0.001).points.count, 4, accuracy: 1)
        let front = box.section(.front, at: 0)[0].points
        XCTAssertEqual(front.map(\.y).max()!, 2, accuracy: 1e-5)
    }

    func testThickness() {
        XCTAssertEqual(Mesh.box(Bounds(min: .zero, max: Vec3(1, 1, 0.02))).thinnest()!, 0.02, accuracy: 1e-4)
    }

    func testFileRoundTrip() throws {
        let m = try XCTUnwrap(Mesh(encoded: box.encoded()))
        XCTAssertEqual(m.positions, box.positions); XCTAssertEqual(m.indices, box.indices); XCTAssertEqual(m.colors, box.colors)
        XCTAssertNil(Mesh(encoded: Data([1, 2, 3])))
        XCTAssertNil(Mesh(encoded: box.encoded().dropLast()))
    }

    func testStl() {
        let d = Export.stl(box)
        XCTAssertEqual(d.count, 84 + 12 * 50)
        XCTAssertEqual(d[80], 12)
    }

    func testNumbers() {
        XCTAssertEqual(number(-0.05), "-0.05"); XCTAssertEqual(number(12), "12"); XCTAssertEqual(number(-1.5, 2), "-1.5"); XCTAssertEqual(number(0.00001), "0"); XCTAssertEqual(number(.nan), "0")
    }
}

func XCTAssertEqual(_ a: Int, _ b: Int, accuracy: Int) { XCTAssertLessThanOrEqual(abs(a - b), accuracy) }
