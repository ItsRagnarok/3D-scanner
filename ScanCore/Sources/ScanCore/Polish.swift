import Foundation

/// A depth image kept for the second pass: half the memory, no colour.
public struct StoredFrame: Sendable {
    public let width, height: Int
    public let fx, fy, cx, cy: Float
    /// Tenths of a millimetre; 0 where there is no reading.
    let depth: [UInt16]
    public var pose: Pose
    /// Which frame of the scan this is.
    public var id: Int

    /// `f` should have been through `clean`.
    public init(_ f: DepthFrame, id: Int) {
        width = f.width; height = f.height; fx = f.fx; fy = f.fy; cx = f.cx; cy = f.cy; pose = f.pose; self.id = id
        depth = f.depth.map { $0 > 0 && $0 < 6.5 ? UInt16($0 * 10_000) : 0 }
    }

    public var frame: DepthFrame {
        DepthFrame(width: width, height: height, depth: depth.map { Float($0) / 10_000 }, fx: fx, fy: fy, cx: cx, cy: cy, pose: pose)
    }
}

/// The second pass. While scanning, each frame can only be compared with what came before it;
/// afterwards every frame is lined up with the finished model, and the model is built again, finer.
public enum Polish {
    /// Improves the poses in place and returns the final volume.
    public static func run(_ frames: inout [StoredFrame], coarse: Float, fine: Float, region: Region?, rounds: Int = 1, truncation: Float? = nil, progress: (Double) -> Void = { _ in }) -> Volume {
        for r in 0..<rounds {
            let v = Volume(voxel: coarse, region: region)
            for (i, f) in frames.enumerated() {
                v.integrate(f.frame)
                if i % 10 == 0 { progress((Double(r) + 0.7 * Double(i) / Double(frames.count)) / Double(rounds + 1)) }
            }
            let old = frames
            var new = old.map(\.pose)
            new.withUnsafeMutableBufferPointer { out in
                let out = out.baseAddress!
                parallel(old.count) { i in
                    let f = old[i].frame
                    guard let p = v.refine(f, from: f.pose, iterations: 6, samples: 5000, hold: 0.25) else { return }
                    let change = p * f.pose.inverse, at = f.pose.apply(Vec3(0, 0, -1))
                    if length(change.apply(at) - at) < 0.03, change.rotationAngle < 0.04 { out[i] = p }
                }
            }
            for i in 0..<frames.count { frames[i].pose = new[i] }
        }
        // Readings far from the agreed surface (a hand that moved, a stray reflection) stay out of the final model.
        let guide = Volume(voxel: coarse, region: region)
        for f in frames { guide.integrate(f.frame) }
        let out = Volume(voxel: fine, truncation: truncation ?? max(fine * 4, 0.012), region: region, maxBlocks: 45_000)
        for (i, s) in frames.enumerated() {
            var f = s.frame
            let limit = guide.truncation * 0.6
            f.depth.withUnsafeMutableBufferPointer { d in
                let d = d.baseAddress!
                parallel(f.height) { v in
                    for u in 0..<s.width where d[v * s.width + u] > 0 {
                        let k = v * s.width + u
                        if let q = guide.sample(s.pose.apply(Vec3((Float(u) - s.cx) / s.fx * d[k], -(Float(v) - s.cy) / s.fy * d[k], -d[k]))), abs(q.distance) > limit { d[k] = 0 }
                    }
                }
            }
            out.integrate(f)
            if i % 10 == 0 { progress((Double(rounds) + Double(i) / Double(frames.count)) / Double(rounds + 1)) }
        }
        return out
    }
}

extension StoredFrame {
    /// All frames of a scan in one file, for looking into a scan that went wrong.
    public static func pack(_ frames: [StoredFrame]) -> Data {
        var out = Bytes()
        out.text("S3DF"); out.u32(UInt32(frames.count))
        for f in frames {
            out.u32(UInt32(f.id)); out.u32(UInt32(f.width)); out.u32(UInt32(f.height))
            for v in [f.fx, f.fy, f.cx, f.cy] { out.f32(v) }
            for v in [f.pose.x, f.pose.y, f.pose.z, f.pose.t] { out.vec(v) }
            f.depth.withUnsafeBytes { out.data.append(contentsOf: $0) }
        }
        return out.data
    }
}
