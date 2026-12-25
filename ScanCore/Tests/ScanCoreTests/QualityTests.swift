import XCTest
@testable import ScanCore

/// A painted bust with folds a few millimetres deep, seen by a depth sensor with the real one's faults and by a camera.
final class QualityTests: XCTestCase {
    static func fold(_ p: Vec3) -> Float { 0.003 * sin(p.y * 210 + 2 * sin(p.x * 40)) * (p.y < 0.22 ? 1 : 0) }
    static let bust = Scene { p in
        var d = length((p - Vec3(0, 0.3, 0)) * Vec3(1, 0.85, 1)) - 0.085
        let q = Vec3(p.x, max(0, p.y - 0.17), p.z), body = length(Vec3(p.x * 0.75, max(0, p.y - 0.12), p.z * 1.1)) - 0.12
        d = min(d, min(body, length(Vec3(q.x, 0, q.z)) - 0.05 + max(0, p.y - 0.28) * 4))
        d = min(d, length(p - Vec3(0, 0.29, 0.09)) - 0.016) // nose
        return max(d - fold(p), -p.y) * 0.8
    }
    static func noise(_ p: Vec3) -> Float {
        var s: Float = 0, a: Float = 0.5, q = p * 45
        for _ in 0..<4 { s += a * sin(q.x + 1.7 * sin(q.y * 0.9)) * cos(q.y * 1.1 + q.z + sin(q.x)); q = Vec3(q.y * 1.9 + 3, q.z * 2.1 + 1, q.x * 2.0 + 5); a *= 0.7 }
        return s
    }
    static func paint(_ p: Vec3) -> Vec3 { let n = noise(p), m = noise(p * 1.7 + 4); return Vec3(130 + 90 * n, 120 + 70 * m, 110 - 60 * n + 30 * m) }

    static func march(_ pose: Pose, _ w: Int, _ h: Int, _ f: Float) -> [Float] {
        var out = [Float](repeating: 0, count: w * h)
        out.withUnsafeMutableBufferPointer { o in
            let o = o.baseAddress!
            parallel(h) { v in
                for u in 0..<w {
                    let ray = Vec3((Float(u) - Float(w) / 2 + 0.5) / f, -(Float(v) - Float(h) / 2 + 0.5) / f, -1), l = length(ray), dir = pose.rotate(ray / l)
                    var t: Float = 0.2
                    for _ in 0..<90 { let d = bust.distance(pose.t + dir * t); t += d; if d < 0.00015 || t > 1.4 { break } }
                    if t < 1.4 { o[v * w + u] = t / l }
                }
            }
        }
        return out
    }

    /// Depth from the sensor: blurred between its few laser dots, with slow waves and grain on top, and a pose that is a bit off.
    /// `bias` is the error that a real sensor repeats in every frame, so that averaging cannot remove it.
    static func depth(_ pose: Pose, _ seed: inout SplitMix, bias: Float = 0) -> DepthFrame {
        let w = 192, h = 144, f: Float = 160
        var d = march(pose, w, h, f)
        for _ in 0..<3 {
            var b = d
            for y in 1..<(h - 1) { for x in 1..<(w - 1) where d[y * w + x] > 0 {
                var s: Float = 0, n: Float = 0
                for j in -1...1 { for i in -1...1 { let q = d[(y + j) * w + x + i]; if q > 0, abs(q - d[y * w + x]) < 0.05 { s += q; n += 1 } } }
                b[y * w + x] = s / n
            } }
            d = b
        }
        let a = (0..<4).map { _ in Float.random(in: 0...6.28, using: &seed) }
        for y in 0..<h { for x in 0..<w where d[y * w + x] > 0 { d[y * w + x] += 0.0035 * sin(Float(x) * 0.09 + a[0]) * sin(Float(y) * 0.11 + a[1]) + Float.random(in: -0.003...0.003, using: &seed) } }
        if bias > 0 { for y in 0..<h { for x in 0..<w where d[y * w + x] > 0 {
            let k = d[y * w + x], p = pose.apply(Vec3((Float(x) - Float(w) / 2 + 0.5) / f * k, -(Float(y) - Float(h) / 2 + 0.5) / f * k, -k))
            d[y * w + x] += bias * (0.4 + sin(p.x * 23 + 1) * sin(p.y * 19) * cos(p.z * 21))
        } } }
        return DepthFrame(width: w, height: h, depth: d, fx: f, fy: f, cx: Float(w) / 2 - 0.5, cy: Float(h) / 2 - 0.5, pose: pose)
    }

    static func jitter(_ k: Float, _ seed: inout SplitMix) -> Pose {
        func r() -> Float { Float.random(in: -k...k, using: &seed) }
        return Pose(rotation: Vec3(r(), r(), r()), translation: Vec3(r(), r(), r()))
    }

    /// Moves the mesh as a whole to where it fits the bust best: only its shape is judged.
    static func settled(_ m: Mesh) -> Mesh {
        var out = m
        let pick = stride(from: 0, to: m.positions.count, by: 9)
        for _ in 0..<12 {
            var A = [Double](repeating: 0, count: 36), b = [Double](repeating: 0, count: 6)
            for i in pick where out.positions[i].y > 0.02 {
                let p = out.positions[i], d = bust.distance(p), h: Float = 0.001
                let g = Vec3(bust.distance(p + Vec3(h, 0, 0)) - d, bust.distance(p + Vec3(0, h, 0)) - d, bust.distance(p + Vec3(0, 0, h)) - d) / h, r = cross(p, g)
                let J = [r.x, r.y, r.z, g.x, g.y, g.z].map(Double.init)
                for x in 0..<6 { b[x] -= J[x] * Double(d); for y in 0..<6 { A[x * 6 + y] += J[x] * J[y] } }
            }
            for x in 0..<6 { A[x * 7] += 1e-6 }
            guard let x = solve(&A, &b) else { break }
            let p = Pose(rotation: Vec3(Float(x[0]), Float(x[1]), Float(x[2])), translation: Vec3(Float(x[3]), Float(x[4]), Float(x[5])))
            for i in out.positions.indices { out.positions[i] = p.apply(out.positions[i]) }
        }
        return out
    }

    func score(_ name: String, _ raw: Mesh) -> (mean: Float, folds: Float) {
        let m = Self.settled(raw)
        let e = m.positions.filter { $0.y > 0.02 }.map { abs(Self.bust.distance($0) / 0.8) }
        // How much of the folds is there: compares the surface with the bust as it would be without them.
        var top: Float = 0, low: Float = 0
        for p in m.positions where p.y > 0.03 && p.y < 0.13 { let f = Self.fold(p), smooth = Self.bust.distance(p) / 0.8 + f; top += f * smooth; low += f * f }
        let r = (e.reduce(0, +) / Float(e.count), top / low)
        print("QUALITY", name, "error", r.0 * 1000, "mm, folds", r.1, "triangles", m.triangleCount)
        return r
    }

    func testSecondPassTextureAndRelief() throws {
        var seed = SplitMix(s: 11), t = Date()
        func lap(_ s: String) { print("TIME", s, Date().timeIntervalSince(t)); t = Date() }
        let aim = Vec3(0, 0.2, 0), region = Region(center: .zero, radius: 0.3, bottom: -0.02, top: 0.5)
        func eye(_ i: Int, _ n: Int) -> Vec3 { let a = Float(i) / Float(n) * 4 * .pi; return Vec3(sin(a) * 0.55, i < n / 2 ? 0.25 : 0.5, cos(a) * 0.55) }
        // Live pass.
        let live = Volume(voxel: 0.004, region: region)
        var tracker = Tracker(), stored: [StoredFrame] = [], drift = Pose(), truth: [Pose] = []
        for i in 0..<120 {
            let real = Pose.looking(from: eye(i, 120), to: aim)
            var f = Self.depth(real, &seed)
            f.clean(minConfidence: 0, range: 0.1...1.2)
            drift = Self.jitter(0.0006, &seed) * drift
            f.pose = drift * real
            f.pose = tracker.track(f, in: live)
            live.integrate(f)
            stored.append(StoredFrame(f, id: i)); truth.append(real)
        }
        lap("live")
        var before = live.surface(minWeight: 0.5)
        before.removeCrumbs(); before.smooth(passes: 4)
        let a = score("live   ", before)
        let fine = Polish.run(&stored, coarse: 0.004, fine: 0.003, region: region)
        var m = fine.surface(minWeight: 0.5)
        m.removeCrumbs(); m.smooth(passes: 2)
        lap("polish")
        let b = score("polish ", m)

        // Photos, taken with some of the depth frames.
        let w = 960, h = 720, f: Float = 800
        var photos: [Photo] = [], images: [Pixels] = []
        for i in stride(from: 0, to: 120, by: 4) {
            let z = Self.march(truth[i], w, h, f), bright = Float.random(in: 0.85...1.15, using: &seed)
            var rgb = [UInt8](repeating: 0, count: w * h * 3)
            rgb.withUnsafeMutableBufferPointer { o in
                let o = o.baseAddress!
                parallel(h) { v in for u in 0..<w { let d = z[v * w + u]; if d > 0 {
                    let c = Self.paint(truth[i].apply(Vec3((Float(u) - Float(w) / 2 + 0.5) / f * d, -(Float(v) - Float(h) / 2 + 0.5) / f * d, -d))) * bright
                    for k in 0..<3 { o[(v * w + u) * 3 + k] = UInt8(max(0, min(255, c[k]))) }
                } } }
            }
            photos.append(Photo(width: w, height: h, fx: f, fy: f, cx: Float(w) / 2 - 0.5, cy: Float(h) / 2 - 0.5, pose: stored[i].pose)); images.append(Pixels(width: w, height: h, rgb: rgb))
        }
        lap("photos")
        func paintError(_ m: Mesh, _ photos: [Photo], _ name: String) -> Float {
            let p = Painter(m, side: 1024)
            p.plan(photos, slack: 0.008)
            for (i, q) in photos.enumerated() { p.add(q, images[i], index: i, slack: 0.008) }
            let (skin, out) = p.finish()
            var e: Float = 0, n: Float = 0, gain: Float = 0, base: Float = 0
            var pairs: [(Vec3, Vec3)] = []
            for t in 0..<out.triangleCount where t % 7 == 0 {
                let (a, b, c) = out.triangle(t), mid = (out.positions[a] + out.positions[b] + out.positions[c]) / 3
                guard mid.y > 0.03 else { continue }
                let uv = (skin.uv[t * 3] + skin.uv[t * 3 + 1] + skin.uv[t * 3 + 2]) / 3 * Float(skin.side), k = (Int(uv.y) * skin.side + Int(uv.x)) * 4
                let got = Vec3(Float(skin.rgba[k]), Float(skin.rgba[k + 1]), Float(skin.rgba[k + 2])), want = Self.paint(mid)
                pairs.append((got, want)); gain += want.x; base += got.x
            }
            for (g, w) in pairs { e += abs(g.x * gain / base - w.x); n += 1 }
            // Contrast that survived: 1 is as crisp as the thing itself, less is blurred.
            let mg = pairs.reduce(Vec3.zero) { $0 + $1.0 } / n, mw = pairs.reduce(Vec3.zero) { $0 + $1.1 } / n
            let crisp = (pairs.reduce(Float(0)) { let d = $1.0 - mg; return $0 + dot(d, d) } / pairs.reduce(Float(0)) { let d = $1.1 - mw; return $0 + dot(d, d) }).squareRoot()
            print("QUALITY paint", name, "crisp", crisp, e / n, "of 255, texel", p.texel * 1000, "mm")
            return e / n
        }
        let rough = m.simplified(to: 40_000), before2 = paintError(rough, photos, "before align")
        Align.run(&photos, on: m, slack: 0.008, load: { images[$0] })
        lap("align")
        let after = paintError(rough, photos, "after align ")
        t = Date()
        let r = Relief.carve(m, photos: photos, load: { images[$0] }, reach: 0.006, spacing: 0.0009, slack: 0.008)
        lap("relief")
        print("moved", r.moved)
        let c = score("relief ", r.mesh)
        var photos2 = photos
        Align.run(&photos2, on: r.mesh, slack: 0.006, load: { images[$0] })
        _ = paintError(rough, photos2, "align twice on rough")
        let r2 = Relief.carve(r.mesh, photos: photos2, load: { images[$0] }, reach: 0.003, spacing: 0.0007, slack: 0.006)
        let d = score("relief2", r2.mesh)
        XCTAssertGreaterThan(d.folds, 0.8)
        XCTAssertLessThan(d.mean, a.mean * 0.5)
        let light = r2.mesh.simplified(to: 40_000)
        XCTAssertLessThan(paintError(light, photos2, "after relief2"), after)
        if let dir = ProcessInfo.processInfo.environment["SCAN_OUT"] {
            let p = Painter(light, side: 1024)
            p.plan(photos2, slack: 0.006)
            for (i, q) in photos2.enumerated() { p.add(q, images[i], index: i, slack: 0.006) }
            let (skin, out) = p.finish(), u = URL(fileURLWithPath: dir)
            try before.encoded().write(to: u.appendingPathComponent("before.s3d")); try out.encoded().write(to: u.appendingPathComponent("after.s3d"))
            try Data(skin.rgba).write(to: u.appendingPathComponent("skin.rgba"))
            try skin.uv.withUnsafeBytes { Data($0) }.write(to: u.appendingPathComponent("skin.uv"))
        }
        XCTAssertLessThan(after, before2)
        XCTAssertGreaterThan(c.folds, b.folds)
        XCTAssertLessThan(c.mean, b.mean)
    }

    func testShake() {
        for shake in [Float(0.005)] { for rounds in [1] {
            var seed = SplitMix(s: 5)
            let region = Region(center: .zero, radius: 0.3, bottom: -0.02, top: 0.5), live = Volume(voxel: 0.004, region: region)
            var tracker = Tracker(), stored: [StoredFrame] = [], drift = Pose()
            for i in 0..<160 {
                let a = Float(i) / 160 * 4 * .pi, real = Pose.looking(from: Vec3(sin(a) * 0.55, i < 80 ? 0.25 : 0.5, cos(a) * 0.55), to: Vec3(0, 0.2, 0))
                var f = Self.depth(real, &seed)
                f.clean(minConfidence: 0, range: 0.1...1.2)
                drift = Self.jitter(0.001, &seed) * drift
                let sway = Pose(rotation: Vec3(0, 0, 0.02 * sin(Float(i) * 0.3)), translation: .zero)
                f.pose = Self.jitter(shake, &seed) * sway * drift * real
                f.pose = tracker.track(f, in: live)
                live.integrate(f)
                stored.append(StoredFrame(f, id: i))
            }
            var x = live.surface(minWeight: 0.5); x.removeCrumbs(); x.smooth(passes: 4)
            let a = score("shake \(shake) live, rejected \(tracker.rejected)", x)
            let v = Polish.run(&stored, coarse: 0.004, fine: 0.003, region: region, rounds: rounds)
            var y = v.surface(minWeight: 0.5); y.removeCrumbs(); y.smooth(passes: 2)
            let b = score("shake \(shake) polish \(rounds)", y)
            XCTAssertLessThan(b.mean, a.mean)
        } }
    }

    /// The sensor itself is wrong by several millimetres, the same way in every frame.
    func testBiasedSensor() {
        var seed = SplitMix(s: 21), t = Date()
        func lap(_ s: String) { print("TIME", s, Date().timeIntervalSince(t)); t = Date() }
        let region = Region(center: .zero, radius: 0.3, bottom: -0.02, top: 0.5), live = Volume(voxel: 0.004, region: region)
        var tracker = Tracker(), stored: [StoredFrame] = [], drift = Pose(), truth: [Pose] = []
        for i in 0..<120 {
            let a = Float(i) / 120 * 4 * .pi, real = Pose.looking(from: Vec3(sin(a) * 0.55, i < 60 ? 0.25 : 0.5, cos(a) * 0.55), to: Vec3(0, 0.2, 0))
            var f = Self.depth(real, &seed, bias: 0.008)
            f.clean(minConfidence: 0, range: 0.1...1.2)
            drift = Self.jitter(0.0006, &seed) * drift
            f.pose = drift * real
            f.pose = tracker.track(f, in: live)
            live.integrate(f)
            stored.append(StoredFrame(f, id: i)); truth.append(real)
        }
        var m = Polish.run(&stored, coarse: 0.004, fine: 0.003, region: region).surface(minWeight: 0.5)
        m.removeCrumbs(); m.smooth(passes: 2)
        func shoot(_ w: Int) -> ([Photo], [Pixels]) {
            let h = w * 3 / 4, f = Float(w) / 1.2
            var start: [Photo] = [], images: [Pixels] = []
        for i in stride(from: 0, to: 120, by: 4) {
            let z = Self.march(truth[i], w, h, f)
            var rgb = [UInt8](repeating: 0, count: w * h * 3)
            rgb.withUnsafeMutableBufferPointer { o in
                let o = o.baseAddress!
                parallel(h) { v in for u in 0..<w { let d = z[v * w + u]; if d > 0 {
                    let c = Self.paint(truth[i].apply(Vec3((Float(u) - Float(w) / 2 + 0.5) / f * d, -(Float(v) - Float(h) / 2 + 0.5) / f * d, -d)))
                    for k in 0..<3 { o[(v * w + u) * 3 + k] = UInt8(max(0, min(255, c[k]))) }
                } } }
            }
            start.append(Photo(width: w, height: h, fx: f, fy: f, cx: Float(w) / 2 - 0.5, cy: Float(h) / 2 - 0.5, pose: stored[i].pose)); images.append(Pixels(width: w, height: h, rgb: rgb))
        }
            return (start, images)
        }
        let (start, images) = shoot(960)
        lap("setup")
        var photos = start
        let rough = score("biased lidar", m), out = Relief.refine(m, photos: &photos, reach: 0.006, pixel: 0.0008, slack: 0.01, load: { i, _ in images[i] }), fine = score("refined     ", out)
        lap("refine")
        XCTAssertLessThan(fine.mean, rough.mean * 0.48)
        XCTAssertGreaterThan(fine.folds, 0.84)
    }
}
