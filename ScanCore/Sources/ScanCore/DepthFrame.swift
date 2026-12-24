import Foundation

/// One depth image from LiDAR or TrueDepth, with the camera that took it.
public struct DepthFrame {
    public var width: Int
    public var height: Int
    /// Metres along the camera axis; 0 where there is no reading.
    public var depth: [Float]
    /// 0 low, 1 medium, 2 high. Empty means that all readings are good.
    public var confidence: [UInt8]
    /// RGB, three bytes a pixel, any size with the same framing as the depth. Empty means no colour.
    public var color: [UInt8]
    public var colorWidth: Int
    public var colorHeight: Int
    /// Intrinsics in depth pixels.
    public var fx, fy, cx, cy: Float
    public var pose: Pose

    public init(width: Int, height: Int, depth: [Float], confidence: [UInt8] = [], color: [UInt8] = [], colorWidth: Int = 0, colorHeight: Int = 0,
                fx: Float, fy: Float, cx: Float, cy: Float, pose: Pose) {
        self.width = width; self.height = height; self.depth = depth; self.confidence = confidence
        self.color = color; self.colorWidth = colorWidth; self.colorHeight = colorHeight
        self.fx = fx; self.fy = fy; self.cx = cx; self.cy = cy; self.pose = pose
    }

    @inlinable public func cameraPoint(_ u: Int, _ v: Int, _ d: Float) -> Vec3 {
        Vec3((Float(u) - cx) / fx * d, -(Float(v) - cy) / fy * d, -d)
    }

    /// Which way the surface faces at each pixel, in camera space; zero where the neighbours do not agree.
    func normals() -> [Vec3] {
        var out = [Vec3](repeating: .zero, count: width * height)
        for v in 1..<(height - 1) {
            for u in 1..<(width - 1) {
                let i = v * width + u, d = depth[i]
                let l = depth[i - 1], r = depth[i + 1], a = depth[i - width], b = depth[i + width]
                guard d > 0, l > 0, r > 0, a > 0, b > 0 else { continue }
                let n = normalize(cross(cameraPoint(u + 1, v, r) - cameraPoint(u - 1, v, l), cameraPoint(u, v - 1, a) - cameraPoint(u, v + 1, b)))
                out[i] = n
            }
        }
        return out
    }

    /// Drops unsure readings, readings out of range and the "flying" pixels between a near edge and what is behind it.
    public mutating func clean(minConfidence: UInt8, range: ClosedRange<Float>) {
        let w = width, h = height, src = depth
        for i in 0..<src.count {
            let d = src[i]
            if !(d.isFinite && range.contains(d)) || (!confidence.isEmpty && confidence[i] < minConfidence) { depth[i] = 0 }
        }
        for v in 0..<h {
            for u in 0..<w {
                let i = v * w + u, d = src[i]
                guard depth[i] > 0 else { continue }
                let jump = 0.02 + 0.03 * d
                if (u > 0 && src[i - 1] > d + jump) || (u < w - 1 && src[i + 1] > d + jump) || (v > 0 && src[i - w] > d + jump) || (v < h - 1 && src[i + w] > d + jump) {
                    // On the near side of an edge the reading is often a mix of both surfaces.
                    depth[i] = 0
                }
            }
        }
    }
}

/// The space that belongs to the subject. Readings outside it are ignored.
public struct Region: Sendable {
    public var center: Vec3
    public var radius: Float
    public var bottom: Float
    public var top: Float

    public init(center: Vec3, radius: Float, bottom: Float, top: Float) {
        self.center = center; self.radius = radius; self.bottom = bottom; self.top = top
    }

    @inlinable public func contains(_ p: Vec3) -> Bool {
        let dx = p.x - center.x, dz = p.z - center.z
        return p.y >= bottom && p.y <= top && dx * dx + dz * dz <= radius * radius
    }
}

extension DepthFrame {
    /// Height of the level surface below the subject: the ground a person stands on, or the table an object sits on.
    public func ground(near spot: Vec3, within radius: Float) -> Float? {
        var bins: [Int: Int] = [:], total = 0
        let step = 0.01 as Float
        for (i, n) in normals().enumerated() where n != .zero {
            let p = pose.apply(cameraPoint(i % width, i / width, depth[i])), dx = p.x - spot.x, dz = p.z - spot.z
            guard pose.rotate(n).y > 0.92, p.y < spot.y - 0.01, dx * dx + dz * dz < radius * radius else { continue }
            bins[Int((p.y / step).rounded()), default: 0] += 1
            total += 1
        }
        guard total > 60 else { return nil }
        let best = bins.keys.max { a, b in weight(a, bins) < weight(b, bins) }!
        let near = (best - 1)...(best + 1), sum = near.reduce(Float(0)) { $0 + Float($1 * (bins[$1] ?? 0)) }
        return sum / Float(weight(best, bins)) * step
    }

    private func weight(_ k: Int, _ b: [Int: Int]) -> Int { (b[k - 1] ?? 0) + (b[k] ?? 0) + (b[k + 1] ?? 0) }

    /// Distance to what is in the middle of the picture.
    public var centerDistance: Float? {
        var d: [Float] = []
        for v in (height / 2 - 4)...(height / 2 + 4) { for u in (width / 2 - 4)...(width / 2 + 4) { let q = depth[v * width + u]; if q > 0 { d.append(q) } } }
        guard d.count > 20 else { return nil }
        return d.sorted()[d.count / 2]
    }
}
