import XCTest
@testable import ScanCore

/// Everything that goes wrong on a real phone, at once: a floor measured crooked, a sensor with its own opinion,
/// a position that jumps, and a person who sways.
final class RoughTests: XCTestCase {
    func bias(_ p: Vec3) -> Float { 0.011 * (0.3 + sin(p.x * 7 + 1) * cos(p.z * 6)) }

    func scan(jump: Float) throws -> (Mesh, Tracker, Mesh, Int, Mesh) {
        var seed = SplitMix(s: 31)
        let truth = try PlainTests.sample("person"), rays = RayCaster(truth), b = truth.bounds, w = 192, h = 256, f: Float = 200, voxel: Float = 0.008
        let region = Region(center: .zero, radius: 0.65, bottom: -0.024, top: 2.2), live = Volume(voxel: voxel, region: region)
        var tracker = Tracker(), stored: [StoredFrame] = [], ground: Float?, skipped = 0
        for i in 0..<150 {
            let a = Float(i) / 150 * 4 * .pi, mid = Vec3(0, b.center.y + 0.5 * sin(Float(i) * 0.17), 0), real = Pose.looking(from: mid + Vec3(sin(a) * 1.35, 0.3, cos(a) * 1.35), to: mid)
            // The person leans a little; seen from the body that is the camera moving.
            let sway = Pose(rotation: Vec3(0.006 * sin(Float(i) * 0.11), 0, 0.006 * cos(Float(i) * 0.09)), translation: .zero), eye = sway.inverse * real
            var d = [Float](repeating: 0, count: w * h)
            d.withUnsafeMutableBufferPointer { o in
                let o = o.baseAddress!
                parallel(h) { v in for u in 0..<w {
                    let c = Vec3((Float(u) - Float(w) / 2 + 0.5) / f, -(Float(v) - Float(h) / 2 + 0.5) / f, -1), l = length(c), r = eye.rotate(c / l), g = real.rotate(c / l)
                    var t = rays.hit(eye.t, r) ?? .infinity
                    if g.y < 0 { t = min(t, -real.t.y / g.y) }
                    if t < 5 { o[v * w + u] = t / l + self.bias(real.t + g * t) }
                } }
            }
            let phase = Float.random(in: 0...6, using: &seed)
            for k in 0..<d.count where d[k] > 0 { d[k] += 0.004 * sin(Float(k % w) * 0.08 + phase) * cos(Float(k / w) * 0.07) + Float.random(in: -0.004...0.004, using: &seed) }
            // ARKit corrects itself and the whole world shifts.
            let shift = i > 80 ? Pose(rotation: Vec3(0, 0.01, 0), translation: Vec3(jump, 0, -jump * 0.6)) : Pose()
            var frame = DepthFrame(width: w, height: h, depth: d, fx: f, fy: f, cx: Float(w) / 2 - 0.5, cy: Float(h) / 2 - 0.5, pose: shift * real)
            frame.clean(minConfidence: 0, range: 0.1...2.6)
            if ground == nil { ground = frame.ground(near: .zero, within: 1) }
            frame.pose = tracker.track(frame, in: live)
            if tracker.isLost { skipped += 1; continue }
            live.integrate(frame)
            stored.append(StoredFrame(frame, id: i))
        }
        let g = try XCTUnwrap(ground)
        let raw = Polish.run(&stored, coarse: voxel, fine: 0.004, region: region).surface(minWeight: 1.2)
        var m = raw.withoutFloor(at: g, band: 0.0128)
        m.removeCrumbs(share: 0.08)
        return (m, tracker, truth, skipped, raw)
    }

    func testCrookedFloorIsRemoved() throws {
        let (cleaned, _, truth, _, raw) = try scan(jump: 0)
        // Anything low down that is not near a shoe is floor.
        let rays = RayCaster(truth)
        func stray(_ m: Mesh) -> Double {
            var sum = 0.0
            for t in 0..<m.triangleCount {
                let (a, b, c) = m.triangle(t), p = (m.positions[a] + m.positions[b] + m.positions[c]) / 3
                guard p.y < 0.05 else { continue }
                let near = (0..<16).contains { k in let a = Float(k) / 16 * 2 * .pi; return (rays.hit(Vec3(p.x, 0.03, p.z), Vec3(cos(a), 0, sin(a))) ?? 1) < 0.03 }
                if !near { sum += Double(length(cross(m.positions[b] - m.positions[a], m.positions[c] - m.positions[a]))) / 2 }
            }
            return sum * 1e4
        }
        XCTAssertGreaterThan(stray(raw), 1000, "the test must have a floor to remove")
        let m = cleaned
        print("QUALITY floor left over", stray(m), "of", stray(raw), "cm2, height", m.bounds.size.y)
        XCTAssertLessThan(stray(m), 15)
        XCTAssertEqual(m.bounds.size.y, 1.79, accuracy: 0.03)
    }

    func testRecoversFromAJump() throws {
        var calm: Float?
        for jump in [Float(0), 0.04] {
            let (m, tracker, truth, skipped, _) = try scan(jump: jump), rays = RayCaster(truth), n = m.normals()
            var e: [Float] = []
            for i in stride(from: 0, to: m.positions.count, by: 5) where m.positions[i].y > 0.1 {
                let p = m.positions[i]
                e.append(min(rays.hit(p - n[i] * 1e-5, n[i]) ?? 0.05, rays.hit(p + n[i] * 1e-5, -n[i]) ?? 0.05, 0.05))
            }
            e.sort()
            print("QUALITY jump", jump, "mean", e.reduce(0, +) / Float(e.count) * 1000, "worst", e[e.count * 97 / 100] * 1000, "skipped", skipped, "rejected", tracker.rejected)
            let mean = e.reduce(0, +) / Float(e.count)
            if let calm { XCTAssertLessThan(mean, calm * 1.05, "a jump must leave no trace") } else { calm = mean }
            XCTAssertLessThan(skipped, 20)
        }
    }
}
