import Foundation

/// A sharp picture taken by the camera during the scan, with where it was taken from.
public struct Photo: Sendable, Codable {
    public var width, height: Int
    public var fx, fy, cx, cy: Float
    public var pose: Pose
    /// Brightness that evens this picture out with the others.
    public var gain: Vec3 = Vec3(1, 1, 1)
    /// How crisp the picture is compared with the others, about 1. Nil when unknown.
    public var crispness: Float?

    public init(width: Int, height: Int, fx: Float, fy: Float, cx: Float, cy: Float, pose: Pose) {
        self.width = width; self.height = height; self.fx = fx; self.fy = fy; self.cx = cx; self.cy = cy; self.pose = pose
    }

    /// The same view with another number of pixels.
    public func scaled(width w: Int) -> Photo {
        let k = Float(w) / Float(width)
        var p = self
        p.width = w; p.height = Int((Float(height) * k).rounded())
        p.fx *= k; p.fy *= k; p.cx = (cx + 0.5) * k - 0.5; p.cy = (cy + 0.5) * k - 0.5
        return p
    }

    @inline(__always) func project(_ p: Vec3) -> Vec3 {
        let q = pose.applyInverse(p), z = -q.z
        return Vec3(q.x / z * fx + cx, -q.y / z * fy + cy, z)
    }
}

/// Pixels of a photo, RGB.
public struct Pixels: Sendable {
    public var width, height: Int
    public var rgb: [UInt8]
    public init(width: Int, height: Int, rgb: [UInt8]) { self.width = width; self.height = height; self.rgb = rgb }

    func gray(width w: Int) -> Gray {
        // Area average, so that shrinking does not alias.
        let k = max(1, width / w), gw = width / k, gh = height / k
        var g = [UInt16](repeating: 0, count: gw * gh)
        rgb.withUnsafeBufferPointer { s in
            g.withUnsafeMutableBufferPointer { out in
                let out = out.baseAddress!
                parallel(gh) { y in
                    for x in 0..<gw {
                        var sum: Float = 0
                        for j in 0..<k { for i in 0..<k { let q = ((y * k + j) * width + x * k + i) * 3; sum += Float(s[q]) * 0.3 + Float(s[q + 1]) * 0.59 + Float(s[q + 2]) * 0.11 } }
                        out[y * gw + x] = UInt16(sum / Float(k * k) * 128)
                    }
                }
            }
        }
        return Gray(width: gw, height: gh, v: g)
    }
}

/// Brightness, kept in 1/128 steps so that sixty photos fit in memory.
struct Gray: Sendable {
    var width, height: Int
    var v: [UInt16]

    init(width: Int, height: Int, v: [UInt16]) { self.width = width; self.height = height; self.v = v }

    func blurred() -> Gray {
        let w = width, h = height
        func pass(_ s: [UInt16], _ dx: Int, _ dy: Int) -> [UInt16] {
            var out = s
            s.withUnsafeBufferPointer { s in
                out.withUnsafeMutableBufferPointer { o in
                    let o = o.baseAddress!
                    parallel(h) { y in
                        for x in 0..<w {
                            var sum: UInt32 = 8
                            for i in 0..<5 {
                                let j = min(h - 1, max(0, y + (i - 2) * dy)), k = min(w - 1, max(0, x + (i - 2) * dx))
                                let share: UInt32 = i == 2 ? 6 : i % 4 == 0 ? 1 : 4
                                sum += UInt32(s[j * w + k]) * share
                            }
                            o[y * w + x] = UInt16(sum / 16)
                        }
                    }
                }
            }
            return out
        }
        return Gray(width: w, height: h, v: pass(pass(v, 1, 0), 0, 1))
    }
}

/// How far the nearest surface is at each pixel of a view.
struct DepthMap: Sendable {
    let photo: Photo
    var z: [Float]

    init(_ m: Mesh, _ p: Photo) {
        photo = p
        let w = p.width, h = p.height, pts = m.positions.map(p.project)
        // Bands of rows on different cores.
        let bands = 8, rows = (h + bands - 1) / bands
        var out = [Float](repeating: .infinity, count: w * h)
        out.withUnsafeMutableBufferPointer { buf in
            let buf = buf.baseAddress!
            pts.withUnsafeBufferPointer { pts in
                m.indices.withUnsafeBufferPointer { idx in
                    parallel(bands) { band in
                        let top = band * rows, bottom = min(h, top + rows) - 1
                        for t in stride(from: 0, to: idx.count, by: 3) {
                            let a = pts[Int(idx[t])], b = pts[Int(idx[t + 1])], c = pts[Int(idx[t + 2])]
                            guard a.z > 0.05, b.z > 0.05, c.z > 0.05 else { continue }
                            let y0 = max(top, Int(max(-1e6, min(a.y, b.y, c.y)).rounded(.up))), y1 = min(bottom, Int(min(1e6, max(a.y, b.y, c.y)).rounded(.down)))
                            guard y0 <= y1 else { continue }
                            let x0 = max(0, Int(max(-1e6, min(a.x, b.x, c.x)).rounded(.up))), x1 = min(w - 1, Int(min(1e6, max(a.x, b.x, c.x)).rounded(.down)))
                            guard x0 <= x1 else { continue }
                            let area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)
                            guard abs(area) > 1e-9 else { continue }
                            let k = 1 / area, ia = 1 / a.z, ib = 1 / b.z, ic = 1 / c.z
                            for y in y0...y1 {
                                for x in x0...x1 {
                                    let px = Float(x) - a.x, py = Float(y) - a.y, u = (px * (c.y - a.y) - (c.x - a.x) * py) * k, v = ((b.x - a.x) * py - px * (b.y - a.y)) * k
                                    guard u >= -1e-4, v >= -1e-4, u + v <= 1.0001 else { continue }
                                    let z = 1 / (ia * (1 - u - v) + ib * u + ic * v)
                                    if z < buf[y * w + x] { buf[y * w + x] = z }
                                }
                            }
                        }
                    }
                }
            }
        }
        z = out
    }

    /// True when the camera sees the surface at this spot at the expected depth, neither nearer nor farther.
    @inline(__always) func touches(_ p: Vec3, slack: Float) -> Bool {
        let q = photo.project(p)
        guard q.z > 0.05 else { return false }
        let x = Int(q.x.rounded()), y = Int(q.y.rounded())
        guard x >= 0, y >= 0, x < photo.width, y < photo.height else { return false }
        return z.withUnsafeBufferPointer { abs($0[y * photo.width + x] - q.z) < slack }
    }

    /// True when the point is on the surface that the camera sees, and not at the edge of something nearer.
    @inline(__always) func sees(_ p: Vec3, slack: Float) -> Bool {
        let q = photo.project(p)
        guard q.z > 0.05 else { return false }
        let x = Int(q.x.rounded()), y = Int(q.y.rounded())
        guard x >= 2, y >= 2, x < photo.width - 2, y < photo.height - 2 else { return false }
        return z.withUnsafeBufferPointer { z in
            let w = photo.width
            let k = y * w + x, near = q.z - slack
            return z[k] >= near && z[k - 2] >= near && z[k + 2] >= near && z[k - 2 * w] >= near && z[k + 2 * w] >= near
        }
    }
}

/// The light of a photo without its detail: averages of 16 × 16 pixels.
struct Glow: Sendable {
    let width, height: Int
    private var v: [SIMD3<Float>]
    private static let block = 16

    init(_ px: Pixels) {
        let k = Self.block, w = max(1, px.width / k), h = max(1, px.height / k)
        width = w; height = h
        var out = [SIMD3<Float>](repeating: .zero, count: w * h)
        px.rgb.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                let o = o.baseAddress!
                parallel(h) { y in
                    for x in 0..<w {
                        var sum = SIMD3<Int32>.zero
                        for j in stride(from: 0, to: k, by: 2) { for i in stride(from: 0, to: k, by: 2) { let q = ((y * k + j) * px.width + x * k + i) * 3; sum &+= SIMD3(Int32(s[q]), Int32(s[q + 1]), Int32(s[q + 2])) } }
                        o[y * w + x] = SIMD3<Float>(sum) / Float(k * k / 4)
                    }
                }
            }
        }
        v = out
    }

    /// At a place given in photo pixels.
    @inline(__always) func at(_ x: Float, _ y: Float) -> SIMD3<Float> {
        let fx = max(0, min(Float(width) - 1.001, (x + 0.5) / 16 - 0.5)), fy = max(0, min(Float(height) - 1.001, (y + 0.5) / 16 - 0.5)), i = Int(fx), j = Int(fy), a = fx - Float(i), b = fy - Float(j)
        return v.withUnsafeBufferPointer { v in
            let k = j * width + i, r = i + 1 < width ? 1 : 0, d = j + 1 < height ? width : 0
            let top = v[k] * (1 - a) + v[k + r] * a, low = v[k + d] * (1 - a) + v[k + d + r] * a
            return top * (1 - b) + low * b
        }
    }
}
