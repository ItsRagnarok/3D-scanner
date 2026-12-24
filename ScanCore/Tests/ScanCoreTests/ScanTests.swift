import XCTest
@testable import ScanCore

final class ScanTests: XCTestCase {
    func error(_ m: Mesh, _ s: Scene) -> (mean: Float, worst: Float) {
        let e = m.positions.map { abs(s.distance($0)) }.sorted()
        return (e.reduce(0, +) / Float(e.count), e[Int(Double(e.count) * 0.98)])
    }

    func testBallFromAllSides() {
        var seed = SplitMix(s: 1)
        let ball = Scene.ball(0.15), v = Volume(voxel: 0.006)
        for eye in [Vec3(0.6, 0, 0), Vec3(-0.6, 0, 0), Vec3(0, 0.6, 0), Vec3(0, -0.6, 0), Vec3(0, 0, 0.6), Vec3(0, 0, -0.6)] {
            for k in 0..<3 { v.integrate(ball.frame(.looking(from: eye + Vec3(0.02, 0.03, 0.01) * Float(k), to: .zero), seed: &seed)) }
        }
        let m = v.surface(minWeight: 0.5), e = error(m, ball)
        XCTAssertLessThan(e.mean, 0.0012)
        XCTAssertTrue(m.isClosed, "openings: \(m.openings().map(\.count))")
        XCTAssertEqual(m.volume, 4 / 3 * .pi * pow(0.15, 3), accuracy: 0.0006)
        XCTAssertEqual(Set(m.pieces().triangles).count, 1)
    }

    /// Walks around the figure with drifting poses, the way the phone really behaves.
    func walk(refine: Bool) -> (Mesh, Scene, Volume) {
        var seed = SplitMix(s: 7)
        let s = Scene.figure(), region = Region(center: .zero, radius: 0.7, bottom: -0.03, top: 2), v = Volume(voxel: 0.01, region: region)
        var tracker = Tracker()
        for i in 0..<72 {
            let a = Float(i) / 72 * 2 * .pi, eye = Vec3(sin(a) * 2, 1.0 + 0.4 * sin(a * 3), cos(a) * 2)
            let pose = Pose.looking(from: eye, to: Vec3(0, 0.9, 0))
            var f = s.frame(pose, noise: 0.004, seed: &seed)
            f.clean(minConfidence: 0, range: 0.2...4)
            // Drift that grows to 3 cm and one degree.
            let k = Float(i) / 72, drift = Pose(rotation: Vec3(0, 0.018 * k, 0), translation: Vec3(0.03, 0.004, -0.015) * k)
            f.pose = drift * pose
            if refine { f.pose = tracker.track(f, in: v) }
            v.integrate(f)
        }
        return (v.surface(minWeight: 0.4), s, v)
    }

    func testDriftIsCorrected() {
        let (plain, s, _) = walk(refine: false), (fixed, _, _) = walk(refine: true)
        let a = error(plain, s), b = error(fixed, s)
        print("drift: without \(a), with \(b)")
        XCTAssertLessThan(b.mean, 0.004)
        XCTAssertLessThan(b.mean, a.mean * 0.75)
    }

    func testPersonBecomesPrintable() throws {
        let t0 = Date()
        let (raw, _, v) = walk(refine: true)
        print("walk \(Date().timeIntervalSince(t0)) s, \(v.blockCount) blocks, \(raw.triangleCount) triangles")
        var m = raw.withoutFloor(at: 0, band: 0.015)
        m.removeCrumbs()
        m.smooth(passes: 3)
        print("openings", m.openings().map(\.count).sorted().suffix(12), m.bounds)
        m = m.printable(floor: 0, reach: 0.06, wall: nil)
        XCTAssertTrue(m.isClosed, "rim: \(m.rim().count)")
        XCTAssertEqual(m.bounds.size.y, 1.73, accuracy: 0.03)
        XCTAssertEqual(m.volume, 0.0755, accuracy: 0.012)
        // Feet: the lid is flat.
        XCTAssertEqual(m.positions.map(\.y).min()!, 0, accuracy: 1e-5)
        // Shirt red, legs blue.
        let top = m.positions.indices.filter { m.positions[$0].y > 1.1 }, legs = m.positions.indices.filter { m.positions[$0].y < 0.7 }
        XCTAssertGreaterThan(top.map { Int(m.colors[$0].x) }.reduce(0, +) / top.count, 180)
        XCTAssertGreaterThan(legs.map { Int(m.colors[$0].z) }.reduce(0, +) / legs.count, 150)

        let t1 = Date(), light = m.simplified(to: 8000)
        print("simplify \(Date().timeIntervalSince(t1)) s: \(m.triangleCount) -> \(light.triangleCount)")
        XCTAssertLessThanOrEqual(light.triangleCount, 8000)
        XCTAssertGreaterThan(light.triangleCount, 7900)
        XCTAssertTrue(light.isClosed)
        XCTAssertEqual(light.volume, m.volume, accuracy: m.volume * 0.02)
        let thin = try XCTUnwrap(m.thinnest())
        XCTAssertEqual(thin, 0.09, accuracy: 0.02)
        print("thin", thin)

        if let dir = ProcessInfo.processInfo.environment["SCAN_OUT"] {
            for (n, d) in [("om.stl", Export.stl(light)), ("om.3mf", Export.threeMF(light)), ("om.obj", Export.obj(light)), ("om.ply", Export.ply(light, points: false)), ("om.glb", Export.glb(light))] {
                try d.write(to: URL(fileURLWithPath: dir).appendingPathComponent(n))
            }
            let o = light.section(.top, at: 1.0), b = light.bounds
            try Export.dxf([("PLAN", o, SIMD2(b.size.x, b.size.z), SIMD2(b.min.x, -b.max.z))]).write(to: URL(fileURLWithPath: dir).appendingPathComponent("om.dxf"))
        }
    }

    func testLiveChunksCoverTheSameSurface() {
        let (whole, _, v) = walk(refine: false)
        let chunks = v.takeChanges()
        XCTAssertEqual(chunks.reduce(0) { $0 + v.surface(chunk: $1, minWeight: 0.4).triangleCount }, whole.triangleCount)
        XCTAssertTrue(v.takeChanges().isEmpty)
    }
}

final class FrameTests: XCTestCase {
    func testFindsTheGround() throws {
        var seed = SplitMix(s: 3)
        var f = Scene.figure().frame(.looking(from: Vec3(0, 1.3, 2), to: Vec3(0, 0.9, 0)), noise: 0.003, seed: &seed)
        f.clean(minConfidence: 0, range: 0.2...4)
        XCTAssertEqual(try XCTUnwrap(f.ground(near: Vec3(0, 0.9, 0), within: 1.2)), 0, accuracy: 0.006)
        XCTAssertEqual(try XCTUnwrap(f.centerDistance), 1.9, accuracy: 0.1)
    }

    func testAtlasKeepsColours() {
        var m = Mesh.box(Bounds(min: .zero, max: Vec3(1, 1, 1)))
        m.colors[0] = SIMD3(250, 10, 30)
        let a = m.atlas(), k = m.indices.firstIndex(of: 0)!, p = a.uv[k] * Float(a.side), i = (Int(p.y) * a.side + Int(p.x)) * 4
        XCTAssertEqual(Array(a.rgba[i..<(i + 3)]), [250, 10, 30])
        XCTAssertEqual(a.uv.count, 36)
    }
}
