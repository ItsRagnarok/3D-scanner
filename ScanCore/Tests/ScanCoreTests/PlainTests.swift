import XCTest
@testable import ScanCore

/// Things in one or two flat colours, on a floor: here the photos have little to say, and must not make the shape worse.
final class PlainTests: XCTestCase {
    static func sample(_ name: String) throws -> Mesh {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Scanner3D/Models/\(name).s3d")
        return try XCTUnwrap(Mesh(encoded: Data(contentsOf: url)))
    }

    /// Mean and 98th percentile of how far the points of `m` are from the true surface, measured along their normals.
    func miss(_ m: Mesh, _ rays: RayCaster) -> (mean: Float, worst: Float) {
        let n = m.normals()
        let e = stride(from: 0, to: m.positions.count, by: 3).filter { m.positions[$0].y > 0.004 }.map { i -> Float in
            let p = m.positions[i], a = rays.hit(p - n[i] * 1e-5, n[i]) ?? 0.03, b = rays.hit(p + n[i] * 1e-5, -n[i]) ?? 0.03
            return min(a, b, 0.03)
        }.sorted()
        return (e.reduce(0, +) / Float(e.count), e[Int(Float(e.count) * 0.98)])
    }

    func run(_ name: String, distance: Float, voxel: Float, fine: Float, relief: Float, pixel: Float) throws -> (before: (mean: Float, worst: Float), after: (mean: Float, worst: Float)) {
        var seed = SplitMix(s: 9)
        let truth = try Self.sample(name), rays = RayCaster(truth), b = truth.bounds, w = 192, h = 256, f: Float = 200
        let region = Region(center: Vec3(b.center.x, 0, b.center.z), radius: max(b.size.x, b.size.z) * 0.8, bottom: -0.01, top: b.max.y + 0.1), live = Volume(voxel: voxel, region: region)
        var tracker = Tracker(), stored: [StoredFrame] = [], photos: [Photo] = [], images: [Pixels] = [], reals: [Pose] = []
        for i in 0..<110 {
            let a = Float(i) / 110 * 4 * .pi, mid = Vec3(b.center.x, b.center.y + b.size.y * 0.3 * sin(Float(i) * 0.21), b.center.z)
            let real = Pose.looking(from: mid + Vec3(sin(a) * distance, b.size.y * 0.25, cos(a) * distance), to: mid)
            var d = [Float](repeating: 0, count: w * h)
            d.withUnsafeMutableBufferPointer { o in
                let o = o.baseAddress!
                parallel(h) { v in for u in 0..<w {
                    let r = real.rotate(Vec3((Float(u) - Float(w) / 2 + 0.5) / f, -(Float(v) - Float(h) / 2 + 0.5) / f, -1)), l = length(r)
                    var t = rays.hit(real.t, r / l) ?? .infinity
                    if r.y < 0 { t = min(t, -real.t.y / (r.y / l)) }
                    o[v * w + u] = t.isFinite && t < 5 ? t / l : 0
                } }
            }
            let phase = Float.random(in: 0...6, using: &seed)
            for k in 0..<d.count where d[k] > 0 { d[k] += 0.0025 * sin(Float(k % w) * 0.08 + phase) * cos(Float(k / w) * 0.07) + Float.random(in: -0.002...0.002, using: &seed) }
            var frame = DepthFrame(width: w, height: h, depth: d, fx: f, fy: f, cx: Float(w) / 2 - 0.5, cy: Float(h) / 2 - 0.5, pose: real)
            frame.clean(minConfidence: 0, range: 0.1...4)
            frame.pose = tracker.track(frame, in: live)
            live.integrate(frame)
            stored.append(StoredFrame(frame, id: i))
            guard i % 3 == 0 else { continue }
            let W = 480, H = 640, F: Float = 500
            var rgb = [UInt8](repeating: 120, count: W * H * 3)
            rgb.withUnsafeMutableBufferPointer { o in
                let o = o.baseAddress!
                parallel(H) { v in for u in 0..<W {
                    let r = normalize(real.rotate(Vec3((Float(u) - Float(W) / 2 + 0.5) / F, -(Float(v) - Float(H) / 2 + 0.5) / F, -1)))
                    guard let s = rays.spot(real.t, r) else { continue }
                    let (x, y, z) = truth.triangle(s.triangle), c = SIMD3<Float>(truth.colors[x]) * (1 - s.u - s.v) + SIMD3<Float>(truth.colors[y]) * s.u + SIMD3<Float>(truth.colors[z]) * s.v
                    for k in 0..<3 { o[(v * W + u) * 3 + k] = UInt8(max(0, min(255, c[k]))) }
                } }
            }
            for k in 0..<rgb.count { rgb[k] = UInt8(max(0, min(255, Int(rgb[k]) + Int.random(in: -3...3, using: &seed)))) } // camera grain
            reals.append(real); photos.append(Photo(width: W, height: H, fx: F, fy: F, cx: Float(W) / 2 - 0.5, cy: Float(H) / 2 - 0.5, pose: frame.pose)); images.append(Pixels(width: W, height: H, rgb: rgb))
        }
        var m = Polish.run(&stored, coarse: voxel, fine: fine, region: region).surface(minWeight: 1.2).withoutFloor(at: 0, band: max(0.012, voxel * 1.6))
        m.removeCrumbs(share: 0.08); m.smooth(passes: 3)
        func off(_ q: [Photo]) -> Float { zip(q, reals).map { p, r in let c = p.pose * r.inverse; return length(c.apply(b.center) - b.center) }.reduce(0, +) / Float(q.count) * 1000 }
        var trial = photos
        Align.run(&trial, on: m, slack: max(0.006, voxel), load: { images[$0] })
        print("QUALITY poses", name, "mm off before", off(photos), "after align", off(trial))
        XCTAssertLessThan(off(trial), max(off(photos) * 1.8, 2), "photos must not wander off on plain surfaces")
        let x = miss(m, rays), out = Relief.refine(m, photos: &photos, reach: relief, pixel: pixel, slack: max(0.006, voxel), load: { i, _ in images[i] }), y = miss(out, rays)
        print("QUALITY plain", name, "before", x.mean * 1000, x.worst * 1000, "after", y.mean * 1000, y.worst * 1000)
        return (x, y)
    }

    func testJug() throws {
        let r = try run("object", distance: 0.49, voxel: 0.004, fine: 0.002, relief: 0.006, pixel: 0.0012)
        XCTAssertLessThan(r.after.mean, r.before.mean * 1.05)
        XCTAssertLessThan(r.after.worst, r.before.worst * 1.1)
    }

    func testPerson() throws {
        let r = try run("person", distance: 1.4, voxel: 0.008, fine: 0.004, relief: 0.007, pixel: 0.0028)
        XCTAssertLessThan(r.after.mean, r.before.mean * 1.05)
        XCTAssertLessThan(r.after.worst, r.before.worst * 1.1)
    }
}
