import Foundation
@testable import ScanCore

/// A made-up subject and a made-up LiDAR: lets the tests run the real pipeline against a shape we know exactly.
struct Scene {
    var distance: (Vec3) -> Float

    /// A person-sized figure on the floor.
    static func figure(floor: Bool = true) -> Scene {
        func capsule(_ p: Vec3, _ a: Vec3, _ b: Vec3, _ r: Float) -> Float {
            let pa = p - a, ba = b - a, h = max(0, min(1, dot(pa, ba) / dot(ba, ba)))
            return length(pa - ba * h) - r
        }
        return Scene { p in
            var d = length(p - Vec3(0, 1.62, 0)) - 0.11
            d = min(d, capsule(p, Vec3(0, 1.3, 0), Vec3(0, 0.95, 0), 0.15))
            d = min(d, capsule(p, Vec3(0, 1.5, 0), Vec3(0, 1.4, 0), 0.06))
            for s: Float in [-1, 1] {
                d = min(d, capsule(p, Vec3(0.16 * s, 1.38, 0), Vec3(0.34 * s, 0.9, 0.03), 0.045))
                d = min(d, capsule(p, Vec3(0.09 * s, 0.9, 0), Vec3(0.12 * s, 0.05, 0), 0.07))
            }
            return floor ? min(d, p.y) : d
        }
    }

    static func ball(_ r: Float) -> Scene { Scene { length($0) - r } }

    func frame(_ pose: Pose, width: Int = 256, height: Int = 192, noise: Float = 0, seed: inout SplitMix) -> DepthFrame {
        let f = Float(width) * 0.83
        var frame = DepthFrame(width: width, height: height, depth: Array(repeating: 0, count: width * height), color: Array(repeating: 0, count: width * height * 3), colorWidth: width, colorHeight: height,
                               fx: f, fy: f, cx: Float(width) / 2 - 0.5, cy: Float(height) / 2 - 0.5, pose: pose)
        var ts = [Float](repeating: .infinity, count: width * height)
        let camera = frame
        ts.withUnsafeMutableBufferPointer { out in
            let out = out.baseAddress!
            DispatchQueue.concurrentPerform(iterations: height) { v in
                for u in 0..<width {
                    let dir = normalize(pose.rotate(camera.cameraPoint(u, v, 1)))
                    var t: Float = 0.1
                    for _ in 0..<160 { let d = distance(pose.t + dir * t); t += d; if d < 0.0002 || t > 6 { break } }
                    if t < 5 { out[v * width + u] = t }
                }
            }
        }
        for v in 0..<height {
            for u in 0..<width {
                let ray = pose.rotate(frame.cameraPoint(u, v, 1)), l = length(ray), dir = ray / l
                let t = ts[v * width + u]
                guard t < 5 else { continue }
                let i = v * width + u, p = pose.t + dir * t
                frame.depth[i] = t / l + noise * Float.random(in: -1...1, using: &seed)
                frame.color[i * 3] = p.y > 0.95 ? 220 : 40; frame.color[i * 3 + 1] = 90; frame.color[i * 3 + 2] = p.y > 0.95 ? 60 : 200
            }
        }
        return frame
    }
}

struct SplitMix: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
