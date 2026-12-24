import Foundation

struct Voxel {
    var sdf: Float = 1      // distance to the surface in units of the truncation band, positive outside
    var weight: Float = 0
    var r: UInt8 = 0, g: UInt8 = 0, b: UInt8 = 0, colorWeight: UInt8 = 0
}

/// Fuses many noisy depth images into one surface (a sparse truncated signed distance field).
/// Not thread-safe: use it from one queue.
public final class Volume {
    public static let side = 8
    static let cells = 512

    public let voxel: Float
    public let truncation: Float
    public var region: Region?
    /// Stops allocating past this many blocks (about 6 KB each), so a long scan cannot exhaust the phone's memory.
    public var maxBlocks: Int

    private(set) var blocks: [UnsafeMutablePointer<Voxel>] = []
    private(set) var keys: [BlockKey] = []
    private var map = BlockMap()
    private var dirty: [Bool] = []
    public private(set) var frames = 0

    public init(voxel: Float, truncation: Float? = nil, region: Region? = nil, maxBlocks: Int = 40_000) {
        self.voxel = voxel
        self.truncation = truncation ?? max(voxel * 4, 0.012)
        self.region = region
        self.maxBlocks = maxBlocks
    }

    deinit { for b in blocks { b.deallocate() } }

    public var blockCount: Int { blocks.count }
    public var isFull: Bool { blocks.count >= maxBlocks }

    @inline(__always) func find(_ k: BlockKey) -> Int32 { map.find(k) }

    @inline(__always) private func key(_ p: Vec3) -> BlockKey {
        let s = 1 / (voxel * Float(Self.side)), q = (p * s).rounded(.down)
        return BlockKey(Int32(q.x), Int32(q.y), Int32(q.z))
    }

    private func allocate(_ k: BlockKey) {
        guard map.find(k) < 0, blocks.count < maxBlocks else { return }
        let b = UnsafeMutablePointer<Voxel>.allocate(capacity: Self.cells)
        b.initialize(repeating: Voxel(), count: Self.cells)
        map.insert(k, Int32(blocks.count))
        blocks.append(b); keys.append(k); dirty.append(true)
    }

    // MARK: Fusion

    /// Adds one depth image. The frame should have been through `clean` first.
    public func integrate(_ f: DepthFrame) {
        // Surfaces seen at a glancing angle are measured badly: they count less, or not at all.
        var trust = [Float](repeating: 0, count: f.depth.count)
        for (i, n) in f.normals().enumerated() where f.depth[i] > 0 {
            guard n != .zero else { trust[i] = 0.1; continue } // the edge of something thin: better than nothing
            let c = abs(dot(n, normalize(f.cameraPoint(i % f.width, i / f.width, 1))))
            trust[i] = c < 0.2 ? 0 : c
        }
        let w = f.width, h = f.height, step = voxel * Float(Self.side) * 0.5
        var last = BlockKey(.max, .max, .max)
        f.depth.withUnsafeBufferPointer { depth in
            for v in 0..<h {
                for u in 0..<w {
                    let d = depth[v * w + u]
                    guard d > 0, trust[v * w + u] > 0 else { continue }
                    let ray = f.pose.rotate(f.cameraPoint(u, v, 1)), hit = f.pose.t + ray * d
                    if let region, !region.contains(hit) { continue }
                    var s = d - truncation
                    let end = d + truncation
                    while true {
                        let k = key(f.pose.t + ray * s)
                        if k != last { allocate(k); last = k }
                        if s >= end { break }
                        s = min(s + step, end)
                    }
                }
            }
        }
        update(f, trust)
        frames += 1
    }

    private func update(_ f: DepthFrame, _ trust: [Float]) {
        let n = blocks.count, side = Self.side, size = voxel * Float(side), radius = size * 0.87
        let inv = 1 / truncation, w = f.width, h = f.height, hasColor = f.colorWidth > 0
        let sx = hasColor ? Float(f.colorWidth) / Float(w) : 0, sy = hasColor ? Float(f.colorHeight) / Float(h) : 0
        // One step along each world axis, seen from the camera.
        let inverse = f.pose.inverse, ax = inverse.x * voxel, ay = inverse.y * voxel, az = inverse.z * voxel
        let chunk = 64, chunks = (n + chunk - 1) / chunk
        trust.withUnsafeBufferPointer { trust in f.depth.withUnsafeBufferPointer { depth in
            f.color.withUnsafeBufferPointer { color in
                blocks.withUnsafeBufferPointer { blocks in
                    keys.withUnsafeBufferPointer { keys in
                        dirty.withUnsafeMutableBufferPointer { dirty in
                            let flags = dirty.baseAddress!
                            parallel(chunks) { c in
                                for b in (c * chunk)..<min(n, (c + 1) * chunk) {
                                    let k = keys[b], origin = Vec3(Float(k.x), Float(k.y), Float(k.z)) * size
                                    let mid = inverse.apply(origin + size / 2), z = -mid.z
                                    guard z > -radius else { continue }
                                    if z > radius {
                                        let u = mid.x / z * f.fx + f.cx, v = -mid.y / z * f.fy + f.cy, ru = radius / (z - radius * 0.99) * f.fx, rv = radius / (z - radius * 0.99) * f.fy
                                        if u + ru < 0 || v + rv < 0 || u - ru > Float(w) || v - rv > Float(h) { continue }
                                    }
                                    let cells = blocks[b], corner = inverse.apply(origin + voxel / 2)
                                    var touched = false
                                    for iz in 0..<side {
                                        for iy in 0..<side {
                                            var p = corner + az * Float(iz) + ay * Float(iy)
                                            var at = cells + (iz * 64 + iy * 8)
                                            for _ in 0..<side {
                                                defer { p += ax; at += 1 }
                                                let z = -p.z
                                                guard z > 0.05 else { continue }
                                                let fu = p.x / z * f.fx + f.cx + 0.5, fv = -p.y / z * f.fy + f.cy + 0.5
                                                guard fu >= 0, fv >= 0, fu < Float(w), fv < Float(h) else { continue }
                                                let pixel = Int(fv) * w + Int(fu), d = depth[pixel], sure = trust[pixel]
                                                guard d > 0, sure > 0 else { continue }
                                                let sdf = d - z
                                                guard sdf > -self.truncation else { continue }
                                                // Along the ray the distance is overstated on slanted surfaces.
                                                let value = min(1, sdf * inv * max(sure, 0.3))
                                                // Near readings are sharper than far ones.
                                                let add = min(2, 1 / max(0.25, d * d)) * sure * (value >= -0.3 ? 1 : max(0.02, 1 - (-0.3 - value) / 0.5)), old = at.pointee.weight
                                                at.pointee.sdf = (at.pointee.sdf * old + value * add) / (old + add)
                                                at.pointee.weight = min(old + add, 80)
                                                touched = true
                                                if hasColor, abs(value) < 0.6 {
                                                    let cu = min(f.colorWidth - 1, Int(fu * sx)), cv = min(f.colorHeight - 1, Int(fv * sy)), i = (cv * f.colorWidth + cu) * 3
                                                    let m = Float(at.pointee.colorWeight), q = 1 / (m + 1)
                                                    at.pointee.r = UInt8(max(0, min(255, (Float(at.pointee.r) * m + Float(color[i])) * q + 0.5)))
                                                    at.pointee.g = UInt8(max(0, min(255, (Float(at.pointee.g) * m + Float(color[i + 1])) * q + 0.5)))
                                                    at.pointee.b = UInt8(max(0, min(255, (Float(at.pointee.b) * m + Float(color[i + 2])) * q + 0.5)))
                                                    if at.pointee.colorWeight < 24 { at.pointee.colorWeight += 1 }
                                                }
                                            }
                                        }
                                    }
                                    if touched { flags[b] = true }
                                }
                            }
                        }
                    }
                }
            }
        } }
    }

    // MARK: Reading the field

    @inline(__always) func cell(_ x: Int32, _ y: Int32, _ z: Int32) -> UnsafeMutablePointer<Voxel>? {
        let b = map.find(BlockKey(x >> 3, y >> 3, z >> 3))
        return b < 0 ? nil : blocks[Int(b)] + (Int(z & 7) * 64 + Int(y & 7) * 8 + Int(x & 7))
    }

    /// Distance in metres and direction away from the surface, or nil where nothing was seen.
    func sample(_ p: Vec3) -> (distance: Float, gradient: Vec3)? {
        let q = p / voxel - 0.5, f = q.rounded(.down), t = q - f
        let x = Int32(f.x), y = Int32(f.y), z = Int32(f.z)
        var c = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
        func get(_ i: Int32, _ j: Int32, _ k: Int32) -> Float? {
            guard let v = cell(x + i, y + j, z + k), v.pointee.weight > 0.5, v.pointee.sdf < 0.99 else { return nil }
            return v.pointee.sdf
        }
        guard let c0 = get(0, 0, 0), let c1 = get(1, 0, 0), let c2 = get(0, 1, 0), let c3 = get(1, 1, 0),
              let c4 = get(0, 0, 1), let c5 = get(1, 0, 1), let c6 = get(0, 1, 1), let c7 = get(1, 1, 1) else { return nil }
        c = (c0, c1, c2, c3, c4, c5, c6, c7)
        @inline(__always) func mix(_ a: Float, _ b: Float, _ s: Float) -> Float { a + (b - a) * s }
        let x00 = mix(c.0, c.1, t.x), x10 = mix(c.2, c.3, t.x), x01 = mix(c.4, c.5, t.x), x11 = mix(c.6, c.7, t.x)
        let y0 = mix(x00, x10, t.y), y1 = mix(x01, x11, t.y)
        let gx = mix(mix(c.1 - c.0, c.3 - c.2, t.y), mix(c.5 - c.4, c.7 - c.6, t.y), t.z)
        let gy = mix(x10 - x00, x11 - x01, t.z), gz = y1 - y0
        return (mix(y0, y1, t.z) * truncation, Vec3(gx, gy, gz) * (truncation / voxel))
    }

    // MARK: Changes since the last look, for the live view

    /// Super-blocks (4 × 4 × 4 blocks) that changed since the last call.
    public func takeChanges() -> Set<BlockKey> {
        var out = Set<BlockKey>()
        for i in 0..<dirty.count where dirty[i] {
            dirty[i] = false
            let k = keys[i]
            out.insert(BlockKey(k.x >> 2, k.y >> 2, k.z >> 2))
        }
        return out
    }
}
