import XCTest
@testable import ScanCore

/// A box with a fine print on it, photographed from many sides by a phone that is never quite sure where it is.
final class CrispTests: XCTestCase {
    static func ink(_ p: Vec3) -> Float { let q = p * 700; return 128 + 100 * (sin(q.x + 2 * sin(q.y * 0.31)) * sin(q.y * 1.1 + q.z)) }

    func testPrintStaysCrisp() {
        var seed = SplitMix(s: 77)
        var m = Mesh.box(Bounds(min: Vec3(-0.1, 0, -0.1), max: Vec3(0.1, 0.2, 0.1)))
        for _ in 0..<5 { m = m.subdivided() }
        let rays = RayCaster(m), w = 960, h = 720, f: Float = 900
        var photos: [Photo] = [], images: [Pixels] = []
        for i in 0..<36 {
            let a = Float(i) / 36 * 2 * .pi, real = Pose.looking(from: Vec3(sin(a) * 0.45, 0.25, cos(a) * 0.45), to: Vec3(0, 0.1, 0)), light = Float.random(in: 0.85...1.15, using: &seed)
            var rgb = [UInt8](repeating: 60, count: w * h * 3)
            rgb.withUnsafeMutableBufferPointer { o in
                let o = o.baseAddress!
                parallel(h) { v in for u in 0..<w {
                    let r = normalize(real.rotate(Vec3((Float(u) - Float(w) / 2 + 0.5) / f, -(Float(v) - Float(h) / 2 + 0.5) / f, -1)))
                    if let t = rays.hit(real.t, r) { let c = UInt8(max(0, min(255, Self.ink(real.t + r * t) * light))); for k in 0..<3 { o[(v * w + u) * 3 + k] = c } }
                } }
            }
            func off() -> Float { Float.random(in: -0.002...0.002, using: &seed) }
            var p = Photo(width: w, height: h, fx: f, fy: f, cx: Float(w) / 2 - 0.5, cy: Float(h) / 2 - 0.5, pose: Pose(rotation: .zero, translation: Vec3(off(), off(), off())) * real)
            p.gain = Vec3(repeating: 1 / light)
            photos.append(p); images.append(Pixels(width: w, height: h, rgb: rgb))
        }
        let painter = Painter(m, side: 2048)
        painter.plan(photos, slack: 0.008)
        for (i, p) in photos.enumerated() { painter.add(p, images[i], index: i, slack: 0.008) }
        let (skin, _) = painter.finish()
        // Contrast of the print on the sides of the box, compared with the original.
        var got: [Float] = [], want: [Float] = []
        for t in stride(from: 0, to: m.triangleCount, by: 3) {
            let (a, b, c) = m.triangle(t), p = (m.positions[a] + m.positions[b] + m.positions[c]) / 3
            guard p.y > 0.02, p.y < 0.18 else { continue }
            let uv = (skin.uv[t * 3] + skin.uv[t * 3 + 1] + skin.uv[t * 3 + 2]) / 3 * Float(skin.side)
            got.append(Float(skin.rgba[(Int(uv.y) * skin.side + Int(uv.x)) * 4])); want.append(Self.ink(p))
        }
        func spread(_ v: [Float]) -> Float { let m = v.reduce(0, +) / Float(v.count); return (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Float(v.count)).squareRoot() }
        let kept = spread(got) / spread(want)
        print("QUALITY crisp", kept, "texel", painter.texel * 1000)
        XCTAssertGreaterThan(kept, 0.8)
    }
}
