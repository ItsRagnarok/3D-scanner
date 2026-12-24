import Foundation

/// A mesh with a picture on it.
public struct Skin: Sendable {
    public var side: Int
    public var rgba: [UInt8]
    /// One coordinate for each corner of each triangle, v pointing down.
    public var uv: [SIMD2<Float>]
    public init(side: Int, rgba: [UInt8], uv: [SIMD2<Float>]) { self.side = side; self.rgba = rgba; self.uv = uv }
}

/// Paints the photos onto the mesh.
public final class Painter {
    private let mesh: Mesh
    private let normals: [Vec3]
    private let side: Int
    /// Square of each triangle: left, top, size in texels; `flip` uses the lower right half.
    private struct Cell { var x, y, size: Int32; var flip: Bool; var turn: Int32 }
    private var cells: [Cell]
    /// Size of one texel on the surface, in metres.
    public let texel: Float
    private var sum: [SIMD4<Float>]

    public init(_ m: Mesh, side: Int = 4096) {
        mesh = m; normals = m.normals(); self.side = side
        let n = m.triangleCount
        var long = [Float](repeating: 0, count: n), turn = [Int32](repeating: 0, count: n)
        for t in 0..<n {
            let (a, b, c) = m.triangle(t), p = [m.positions[a], m.positions[b], m.positions[c]]
            // The corner opposite the longest edge goes in the right angle.
            let e = [length(p[1] - p[2]), length(p[2] - p[0]), length(p[0] - p[1])], k = e.indices.max { e[$0] < e[$1] }!
            turn[t] = Int32(k); long[t] = max(e[(k + 1) % 3], e[(k + 2) % 3])
        }
        // A few sizes only: then neighbours on the model can be neighbours in the picture, and shrinking it for the screen mixes like with like.
        let steps: [Int32] = [2, 3, 4, 5, 6, 8, 10, 12, 16, 20, 24, 32, 48, 64, 96, 128, 192, 256, 384, 512].filter { $0 <= side / 4 }
        func sizes(_ texel: Float) -> [Int32] { long.map { l in let want = l / texel; return steps.first { Float($0) >= want } ?? steps.last! } }
        /// Two triangles share a square of size + 3: one texel of margin on every side and between them.
        func height(_ s: [Int32]) -> Int {
            var count = [Int](repeating: 0, count: side / 4 + 1)
            for v in s { count[Int(v)] += 1 }
            var y = 0
            for v in stride(from: side / 4, through: 2, by: -1) where count[v] > 0 { let w = v + 4, row = side / w; y += ((count[v] + 1) / 2 + row - 1) / row * w }
            return y
        }
        var lo: Float = 1e-5, hi: Float = 10
        for _ in 0..<40 { let mid = (lo * hi).squareRoot(); if height(sizes(mid)) > side { lo = mid } else { hi = mid } }
        texel = hi
        let s = sizes(hi), b = m.bounds, scale = 1023 / max(b.size.x, b.size.y, b.size.z, 1e-6)
        func spread(_ v: Float) -> UInt64 { var x = UInt64(max(0, min(1023, v))); x = (x | x << 16) & 0x30000FF; x = (x | x << 8) & 0x300F00F; x = (x | x << 4) & 0x30C30C3; return (x | x << 2) & 0x9249249 }
        let place = (0..<n).map { t -> UInt64 in
            let q = (m.positions[m.triangle(t).0] - b.min) * scale
            return UInt64(1024 - s[t]) << 32 | spread(q.x) << 2 | spread(q.y) << 1 | spread(q.z)
        }
        let order = (0..<n).sorted { place[$0] < place[$1] }
        cells = [Cell](repeating: Cell(x: 0, y: 0, size: 0, flip: false, turn: 0), count: n)
        var x = 0, y = 0, now: Int32 = -1, odd = false
        for t in order {
            let w = Int(s[t]) + 4
            if s[t] != now { if now >= 0 { y += Int(now) + 4 }; x = 0; now = s[t]; odd = false }
            else if !odd, x + w > side { x = 0; y += w }
            cells[t] = Cell(x: Int32(x), y: Int32(y), size: s[t], flip: odd, turn: turn[t])
            if odd { x += w }
            odd.toggle()
        }
        sum = [SIMD4<Float>](repeating: .zero, count: side * side)
    }

    /// Calls `body` with each texel of a triangle and its weights for the three corners. Margin texels get weights slightly outside.
    @inline(__always) private func texels(_ t: Int, _ body: (Int, Vec3) -> Void) {
        let c = cells[t], s = Int(c.size), k = 1 / Float(s), turn = Int(c.turn)
        for j in -1...(s + 1) {
            for i in -1...(s + 1) where i + j <= s + 1 {
                let u = Float(i) * k, v = Float(j) * k
                var w = Vec3.zero
                w[turn] = 1 - u - v; w[(turn + 1) % 3] = u; w[(turn + 2) % 3] = v
                let x = c.flip ? Int(c.x) + s + 2 - i : Int(c.x) + 1 + i, y = c.flip ? Int(c.y) + s + 2 - j : Int(c.y) + 1 + j
                body(y * side + x, w)
            }
        }
    }

    /// Adds one photo.
    public func add(_ photo: Photo, _ px: Pixels, slack: Float) {
        let p = photo.scaled(width: px.width), map = DepthMap(mesh, p.scaled(width: min(px.width, 960))), n = mesh.triangleCount, chunk = 512
        let w = Float(px.width), h = Float(px.height)
        sum.withUnsafeMutableBufferPointer { sum in
            let sum = sum.baseAddress!
            px.rgb.withUnsafeBufferPointer { rgb in
                parallel((n + chunk - 1) / chunk) { q in
                    for t in (q * chunk)..<min(n, (q + 1) * chunk) {
                        let (a, b, c) = mesh.triangle(t), pa = mesh.positions[a], pb = mesh.positions[b], pc = mesh.positions[c]
                        let mid = (pa + pb + pc) / 3, face = normalize(cross(pb - pa, pc - pa)), to = p.pose.t - mid, l = length(to)
                        guard dot(face, to) / l > 0.12 else { continue }
                        let va = map.sees(pa, slack: slack), vb = map.sees(pb, slack: slack), vc = map.sees(pc, slack: slack)
                        guard va || vb || vc else { continue }
                        let na = normals[a], nb = normals[b], nc = normals[c], whole = va && vb && vc
                        texels(t) { at, k in
                            let pos = pa * k.x + pb * k.y + pc * k.z
                            if !whole, !map.sees(pos, slack: slack) { return }
                            let s = p.project(pos)
                            guard s.x >= 1, s.y >= 1, s.x < w - 2, s.y < h - 2 else { return }
                            let view = p.pose.t - pos, d = length(view), cosine = dot(na * k.x + nb * k.y + nc * k.z, view) / d
                            guard cosine > 0.1 else { return }
                            // Close and head-on wins by a wide margin: averaging many views would blur.
                            let edge = min(1, min(s.x, s.y, w - s.x, h - s.y) / 60)
                            var g = cosine * cosine / d
                            g *= g; g *= g; g *= edge
                            let i = Int(s.x), j = Int(s.y), u = s.x - Float(i), v = s.y - Float(j), o = (j * px.width + i) * 3, r = px.width * 3
                            var color = SIMD4<Float>(0, 0, 0, 1)
                            for ch in 0..<3 {
                                let top = Float(rgb[o + ch]) * (1 - u) + Float(rgb[o + 3 + ch]) * u, low = Float(rgb[o + r + ch]) * (1 - u) + Float(rgb[o + r + 3 + ch]) * u
                                color[ch] = min(255, (top * (1 - v) + low * v) * photo.gain[ch])
                            }
                            sum[at] += color * g
                        }
                    }
                }
            }
        }
    }

    /// The finished skin, and the mesh with vertex colours taken from it. Spots that no photo saw take the colour around them.
    public func finish() -> (Skin, Mesh) {
        var out = mesh, acc = [SIMD4<Float>](repeating: .zero, count: mesh.positions.count)
        for t in 0..<mesh.triangleCount {
            let v = mesh.triangle(t), ids = [v.0, v.1, v.2]
            for k in 0..<3 { let c = sum[corner(t, k)]; if c.w > 0 { acc[ids[k]] += SIMD4(c.x / c.w, c.y / c.w, c.z / c.w, 1) } }
        }
        var known = acc.map { $0.w > 0 }
        for i in acc.indices where known[i] { acc[i] /= acc[i].w }
        for _ in 0..<400 where known.contains(false) {
            var add = [SIMD4<Float>](repeating: .zero, count: acc.count), any = false
            for t in 0..<mesh.triangleCount { let (a, b, c) = mesh.triangle(t); for (i, j) in [(a, b), (b, c), (c, a)] { if known[i], !known[j] { add[j] += acc[i] }; if known[j], !known[i] { add[i] += acc[j] } } }
            for i in acc.indices where !known[i] && add[i].w > 0 { acc[i] = add[i] / add[i].w; known[i] = true; any = true }
            if !any { break }
        }
        let fallback = mesh.colors.count == mesh.positions.count
        out.colors = acc.indices.map { i in
            known[i] ? SIMD3(UInt8(max(0, min(255, acc[i].x))), UInt8(max(0, min(255, acc[i].y))), UInt8(max(0, min(255, acc[i].z)))) : fallback ? mesh.colors[i] : SIMD3(180, 180, 180)
        }
        let colors = out.colors.map { SIMD3<Float>($0) }
        var skin = Skin(side: side, rgba: [UInt8](repeating: 255, count: side * side * 4), uv: [SIMD2<Float>](repeating: .zero, count: mesh.indices.count))
        skin.rgba.withUnsafeMutableBufferPointer { px in
            let px = px.baseAddress!, n = mesh.triangleCount, chunk = 512
            parallel((n + chunk - 1) / chunk) { q in
                for t in (q * chunk)..<min(n, (q + 1) * chunk) {
                    let (a, b, c) = mesh.triangle(t)
                    texels(t) { at, k in
                        let s = sum[at], soft = colors[a] * k.x + colors[b] * k.y + colors[c] * k.z
                        let v = s.w > 0 ? Vec3(s.x, s.y, s.z) / s.w : soft
                        for ch in 0..<3 { px[at * 4 + ch] = UInt8(max(0, min(255, v[ch]))) }
                    }
                }
            }
        }
        for t in 0..<mesh.triangleCount { for k in 0..<3 { let at = corner(t, k); skin.uv[t * 3 + k] = SIMD2(Float(at % side) + 0.5, Float(at / side) + 0.5) / Float(side) } }
        return (skin, out)
    }

    private func corner(_ t: Int, _ k: Int) -> Int {
        let c = cells[t], s = Int(c.size), turn = Int(c.turn), i = k == (turn + 1) % 3 ? s : 0, j = k == (turn + 2) % 3 ? s : 0
        let x = c.flip ? Int(c.x) + s + 2 - i : Int(c.x) + 1 + i, y = c.flip ? Int(c.y) + s + 2 - j : Int(c.y) + 1 + j
        return y * side + x
    }
}
