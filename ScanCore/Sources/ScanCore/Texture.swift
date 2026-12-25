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
    /// Light, averaged over all photos that see a spot, and detail, from the one photo that sees it best.
    /// Averaging the detail too would blur it, because no two photos line up to the last pixel.
    private var sum: [SIMD4<Float>]
    private var detail: [SIMD4<Int16>]
    private var maps: [DepthMap] = []
    /// The chosen photo of each triangle, or -1.
    private var choice: [Int16]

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
        detail = [SIMD4<Int16>](repeating: .zero, count: side * side)
        choice = [Int16](repeating: -1, count: n)
    }

    /// Decides which photo paints which part. Neighbours prefer the same photo, so there are few seams, and they fall where two photos are equally good.
    public func plan(_ photos: [Photo], slack: Float) {
        let n = mesh.triangleCount, best = 6, chunk = 512
        maps = photos.map { DepthMap(mesh, $0.scaled(width: min($0.width, 640))) }
        var views = [Int16](repeating: -1, count: n * best), score = [Float](repeating: 0, count: n * best)
        views.withUnsafeMutableBufferPointer { views in score.withUnsafeMutableBufferPointer { score in
            let views = views.baseAddress!, score = score.baseAddress!
            parallel((n + chunk - 1) / chunk) { q in
                for t in (q * chunk)..<min(n, (q + 1) * chunk) {
                    let (a, b, c) = mesh.triangle(t), p = [mesh.positions[a], mesh.positions[b], mesh.positions[c]], mid = (p[0] + p[1] + p[2]) / 3, face = normalize(normals[a] + normals[b] + normals[c])
                    for (i, f) in photos.enumerated() {
                        let to = f.pose.t - mid, d = length(to), cosine = dot(face, to) / d
                        guard cosine > 0.25, p.allSatisfy({ maps[i].sees($0, slack: slack) }) else { continue }
                        let s = f.project(mid), wide = Float(f.width), tall = Float(f.height)
                        let margin: Float = min(min(s.x, s.y), min(wide - s.x, tall - s.y))
                        let edge: Float = min(1, margin / wide * 12)
                        guard edge > 0 else { continue }
                        // Pixels per area seen, times how crisp the picture is.
                        var v = cosine * edge / d
                        v *= max(0.3, min(1.3, f.crispness ?? 1))
                        var k = best - 1
                        guard v > score[t * best + k] else { continue }
                        while k > 0, score[t * best + k - 1] < v { score[t * best + k] = score[t * best + k - 1]; views[t * best + k] = views[t * best + k - 1]; k -= 1 }
                        score[t * best + k] = v; views[t * best + k] = Int16(i)
                    }
                }
            }
        } }
        for t in 0..<n { choice[t] = views[t * best] }
        // Triangles across each edge.
        var beside = [Int32](repeating: -1, count: n * 3), open = [UInt64: Int32](minimumCapacity: n * 2)
        for t in 0..<n { for e in 0..<3 {
            let a = mesh.indices[t * 3 + e], b = mesh.indices[t * 3 + (e + 1) % 3], k = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let o = open.removeValue(forKey: k) { beside[t * 3 + e] = o / 3; beside[Int(o)] = Int32(t) } else { open[k] = Int32(t * 3 + e) }
        } }
        for _ in 0..<24 {
            let now = choice
            for t in 0..<n where now[t] >= 0 {
                var top: Float = -1
                for k in 0..<best where views[t * best + k] >= 0 {
                    let v = views[t * best + k]
                    var s = score[t * best + k] / score[t * best]
                    for e in 0..<3 { let o = beside[t * 3 + e]; if o >= 0, now[Int(o)] == v { s += 0.3 } }
                    if s > top { top = s; choice[t] = v }
                }
            }
        }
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
    /// - Parameter index: its place in the list given to `plan`.
    public func add(_ photo: Photo, _ px: Pixels, index: Int, slack: Float) {
        let view = photo.scaled(width: px.width), glow = Glow(px), n = mesh.triangleCount, chunk = 512
        sum.withUnsafeMutableBufferPointer { sum in
            detail.withUnsafeMutableBufferPointer { detail in
                px.rgb.withUnsafeBufferPointer { rgb in
                    let s = sum.baseAddress!, d = detail.baseAddress!, c = rgb.baseAddress!
                    parallel((n + chunk - 1) / chunk) { (q: Int) -> Void in
                        for t in (q * chunk)..<min(n, (q + 1) * chunk) { self.paint(t, index: index, view, glow, c, slack, s, d) }
                    }
                }
            }
        }
    }

    private func paint(_ t: Int, index: Int, _ p: Photo, _ glow: Glow, _ rgb: UnsafePointer<UInt8>, _ slack: Float, _ sum: UnsafeMutablePointer<SIMD4<Float>>, _ detail: UnsafeMutablePointer<SIMD4<Int16>>) {
        let (a, b, c) = mesh.triangle(t), pa = mesh.positions[a], pb = mesh.positions[b], pc = mesh.positions[c]
        let mid = (pa + pb + pc) / 3, face = normalize(cross(pb - pa, pc - pa)), to = p.pose.t - mid
        let mine = choice[t] == Int16(index), map = maps[index]
        guard mine || dot(face, to) / length(to) > 0.12 else { return }
        let va = map.sees(pa, slack: slack), vb = map.sees(pb, slack: slack), vc = map.sees(pc, slack: slack)
        guard va || vb || vc else { return }
        let na = normals[a], nb = normals[b], nc = normals[c], whole = va && vb && vc
        let w = Float(p.width), h = Float(p.height), row = p.width * 3
        texels(t) { (at: Int, k: Vec3) -> Void in
            let pos: Vec3 = pa * k.x + pb * k.y + pc * k.z
            if !whole, !mine, !map.sees(pos, slack: slack) { return }
            let s: Vec3 = p.project(pos)
            guard s.x >= 1, s.y >= 1, s.x < w - 2, s.y < h - 2 else { return }
            let view: Vec3 = p.pose.t - pos, d: Float = length(view), normal: Vec3 = na * k.x + nb * k.y + nc * k.z
            let cosine: Float = dot(normal, view) / d
            guard mine || cosine > 0.1 else { return }
            let margin: Float = min(min(s.x, s.y), min(w - s.x, h - s.y))
            var g: Float = max(cosine, 0.05) / d
            g *= g
            g *= g * min(1, margin / 60)
            let light: Vec3 = glow.at(s.x, s.y) * p.gain
            sum[at] += SIMD4<Float>(light * g, g)
            guard mine else { return }
            let i = Int(s.x), j = Int(s.y), u: Float = s.x - Float(i), v: Float = s.y - Float(j), o = j * row + i * 3
            var fine = SIMD4<Int16>(0, 0, 0, 1)
            for ch in 0..<3 {
                let top: Float = Float(rgb[o + ch]) * (1 - u) + Float(rgb[o + 3 + ch]) * u
                let low: Float = Float(rgb[o + row + ch]) * (1 - u) + Float(rgb[o + row + 3 + ch]) * u
                let value: Float = (top * (1 - v) + low * v) * p.gain[ch]
                fine[ch] = Int16(max(-4000, min(4000, (value - light[ch]) * 8)))
            }
            detail[at] = fine
        }
    }

    /// Colour of a texel: light plus detail.
    @inline(__always) private func color(_ at: Int) -> SIMD4<Float> {
        let s = sum[at], d = detail[at]
        guard s.w > 0 else { return .zero }
        var c = s / s.w + SIMD4<Float>(d) / 8
        c.w = 1
        return c
    }

    /// The finished skin, and the mesh with vertex colours taken from it. Spots that no photo saw take the colour around them.
    public func finish() -> (Skin, Mesh) {
        var out = mesh, acc = [SIMD4<Float>](repeating: .zero, count: mesh.positions.count)
        for t in 0..<mesh.triangleCount {
            let v = mesh.triangle(t), ids = [v.0, v.1, v.2]
            for k in 0..<3 { let c = color(corner(t, k)); if c.w > 0 { acc[ids[k]] += c } }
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
                        let s = color(at), soft = colors[a] * k.x + colors[b] * k.y + colors[c] * k.z
                        let v = s.w > 0 ? Vec3(s.x, s.y, s.z) : soft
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
