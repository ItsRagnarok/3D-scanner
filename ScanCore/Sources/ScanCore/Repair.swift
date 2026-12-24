import Foundation

public enum Axis: Int, Sendable { case x, y, z }

extension Mesh {
    /// Smooths without shrinking (Taubin): one step in, one step out.
    public mutating func smooth(passes: Int) {
        guard passes > 0, !isEmpty else { return }
        let n = positions.count
        var degree = [Float](repeating: 0, count: n), fixed = [Bool](repeating: false, count: n)
        for i in indices { degree[Int(i)] += 2 }
        for (a, b) in rim() { fixed[Int(a)] = true; fixed[Int(b)] = true }
        for step in 0..<(passes * 2) {
            let k: Float = step % 2 == 0 ? 0.5 : -0.53
            var sum = [Vec3](repeating: .zero, count: n)
            for t in 0..<triangleCount {
                let (a, b, c) = triangle(t), pa = positions[a], pb = positions[b], pc = positions[c]
                sum[a] += pb + pc; sum[b] += pa + pc; sum[c] += pa + pb
            }
            for i in 0..<n where degree[i] > 0 && !fixed[i] { positions[i] += (sum[i] / degree[i] - positions[i]) * k }
        }
    }

    /// Keeps the side of a flat cut where `axis` is above (or below) `at`.
    public func cut(_ axis: Axis, at: Float, keepAbove: Bool) -> Mesh {
        let i = axis.rawValue, sign: Float = keepAbove ? 1 : -1
        var out = Mesh(), map = [Int32](repeating: -1, count: positions.count), edge: [UInt64: UInt32] = [:]
        let colored = colors.count == positions.count
        // Vertices exactly on the plane would make slivers: push them a hair inside.
        let side = positions.map { p -> Float in let d = (p[i] - at) * sign; return abs(d) < 1e-7 ? 1e-7 : d }
        func keep(_ v: Int) -> UInt32 {
            if map[v] < 0 { map[v] = Int32(out.positions.count); out.positions.append(positions[v]); if colored { out.colors.append(colors[v]) } }
            return UInt32(map[v])
        }
        func split(_ a: Int, _ b: Int) -> UInt32 {
            let lo = min(a, b), hi = max(a, b), k = UInt64(lo) << 32 | UInt64(hi)
            if let e = edge[k] { return e }
            let t = side[lo] / (side[lo] - side[hi])
            var p = positions[lo] + (positions[hi] - positions[lo]) * t
            p[i] = at
            let id = UInt32(out.positions.count)
            out.positions.append(p)
            if colored { out.colors.append(blend(colors[lo], colors[hi], t)) }
            edge[k] = id
            return id
        }
        for t in 0..<triangleCount {
            let (a, b, c) = triangle(t), v = [a, b, c], inside = v.map { side[$0] > 0 }, n = inside.filter { $0 }.count
            if n == 0 { continue }
            if n == 3 { out.indices += [keep(a), keep(b), keep(c)]; continue }
            if n == 1 {
                let s = inside.firstIndex(of: true)!, p = v[s], q = v[(s + 1) % 3], r = v[(s + 2) % 3]
                out.indices += [keep(p), split(p, q), split(p, r)]
            } else {
                let s = inside.firstIndex(of: false)!, p = v[s], q = v[(s + 1) % 3], r = v[(s + 2) % 3]
                let e = split(p, q), f = split(p, r)
                out.indices += [keep(q), keep(r), f, keep(q), f, e]
            }
        }
        return out
    }

    /// Closes openings. Flat ones (a cut through the feet) get a flat lid, the others a patch that dips to their centre.
    /// - Parameter widest: openings larger than this across stay open; nil closes everything.
    /// - Returns: how many were closed.
    @discardableResult
    public mutating func closeOpenings(widest: Float? = nil) -> Int {
        var closed = 0
        let colored = colors.count == positions.count
        for loop in openings() {
            let pts = loop.map { positions[Int($0)] }
            var lo = pts[0], hi = pts[0], mid = Vec3.zero, normal = Vec3.zero, edge: Float = 0
            for (i, p) in pts.enumerated() {
                lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p); mid += p
                normal += cross(p, pts[(i + 1) % pts.count]); edge += length(pts[(i + 1) % pts.count] - p)
            }
            if let widest, length(hi - lo) > widest { continue }
            mid /= Float(pts.count); edge /= Float(pts.count)
            closed += 1
            // The lid runs against the rim's direction.
            let back = Array(loop.reversed()), n = back.count
            if n == 3 { indices += back; continue }
            normal = normalize(normal)
            let bend = pts.map { abs(dot($0 - mid, normal)) }.max()!, across = length(hi - lo)
            if bend < across * 0.02, let lid = Self.earClip(back.map { positions[Int($0)] }, normal: -normal) {
                indices += lid.map { back[$0] }
                continue
            }
            // Rings towards the centre, so the patch has triangles of the same size as the rest.
            let reach = pts.map { length($0 - mid) }.max()!, rings = max(1, min(24, Int(reach / max(edge, 1e-6))))
            var tint = SIMD3<Float>.zero
            if colored { for v in loop { tint += SIMD3<Float>(colors[Int(v)]) }; tint /= Float(n) }
            var ring = back
            for r in 1..<max(rings, 1) {
                let k = Float(r) / Float(rings), base = UInt32(positions.count)
                for (i, v) in back.enumerated() {
                    // Rounds the ring off as it closes in.
                    let p = positions[Int(v)], q = positions[Int(back[(i + n - 1) % n])], s = positions[Int(back[(i + 1) % n])]
                    let soft = p * (1 - k) + (p + q + s) / 3 * k
                    positions.append(soft * (1 - k) + mid * k)
                    if colored { let c = SIMD3<Float>(colors[Int(v)]) * (1 - k) + tint * k; colors.append(SIMD3<UInt8>(c, rounding: .toNearestOrEven)) }
                }
                for i in 0..<n {
                    let j = (i + 1) % n, a = ring[i], b = ring[j], c = base + UInt32(i), d = base + UInt32(j)
                    indices += [a, b, d, a, d, c]
                }
                ring = (0..<n).map { base + UInt32($0) }
            }
            let tip = UInt32(positions.count)
            positions.append(mid)
            if colored { colors.append(SIMD3<UInt8>(tint, rounding: .toNearestOrEven)) }
            for i in 0..<n { indices += [ring[i], ring[(i + 1) % n], tip] }
        }
        return closed
    }

    /// Triangulates one flat polygon. Points run counter-clockwise when seen from the tip of `normal`.
    static func earClip(_ p: [Vec3], normal: Vec3) -> [Int]? {
        let u = normalize(abs(normal.x) < 0.8 ? cross(normal, Vec3(1, 0, 0)) : cross(normal, Vec3(0, 1, 0))), v = cross(normal, u)
        let q = p.map { SIMD2<Double>(Double(dot($0, u)), Double(dot($0, v))) }, n = q.count
        guard n <= 6000 else { return nil }
        func turn(_ a: Int, _ b: Int, _ c: Int) -> Double { (q[b].x - q[a].x) * (q[c].y - q[a].y) - (q[b].y - q[a].y) * (q[c].x - q[a].x) }
        var next = (0..<n).map { ($0 + 1) % n }, prev = (0..<n).map { ($0 + n - 1) % n }, bent = (0..<n).map { turn(prev[$0], $0, next[$0]) < 0 }
        var out: [Int] = [], left = n, i = 0, misses = 0
        out.reserveCapacity((n - 2) * 3)
        while left > 3 {
            let a = prev[i], c = next[i]
            var ear = turn(a, i, c) >= 0
            if ear {
                var k = next[c]
                while k != a {
                    if bent[k], turn(a, i, k) > 0, turn(i, c, k) > 0, turn(c, a, k) > 0 { ear = false; break }
                    k = next[k]
                }
            }
            if ear || misses > left { // a tangled outline still has to close: take the corner as it is
                out += [a, i, c]
                next[a] = c; prev[c] = a; left -= 1; misses = 0
                bent[a] = turn(prev[a], a, next[a]) < 0; bent[c] = turn(prev[c], c, next[c]) < 0
                i = c
            } else { misses += 1; i = c }
        }
        out += [prev[i], i, next[i]]
        return out
    }

    /// Gives an open surface (a room, a single facade) a wall of the given thickness behind it, closed all round.
    public func shell(thickness: Float) -> Mesh {
        var out = self
        let n = normals(), count = UInt32(positions.count)
        out.positions += zip(positions, n).map { $0 - $1 * thickness }
        if !colors.isEmpty { out.colors += colors }
        for t in 0..<triangleCount { out.indices += [indices[t * 3 + 2] + count, indices[t * 3 + 1] + count, indices[t * 3] + count] }
        for (a, b) in rim() { out.indices += [b, a, a + count, b, a + count, b + count] }
        return out
    }

    /// Grows the surface outwards, which thickens fingers and railings.
    public func thickened(by amount: Float) -> Mesh {
        var out = self
        for (i, n) in normals().enumerated() { out.positions[i] += n * amount }
        return out
    }

    /// A closed box.
    public static func box(_ b: Bounds, color: SIMD3<UInt8> = SIMD3(200, 200, 200)) -> Mesh {
        let p = (0..<8).map { Vec3($0 & 1 == 0 ? b.min.x : b.max.x, $0 >> 1 & 1 == 0 ? b.min.y : b.max.y, $0 >> 2 & 1 == 0 ? b.min.z : b.max.z) }
        let quads: [[UInt32]] = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
        return Mesh(positions: p, colors: Array(repeating: color, count: 8), indices: quads.flatMap { [$0[0], $0[1], $0[2], $0[0], $0[2], $0[3]] })
    }
}

@inline(__always) func blend(_ a: SIMD3<UInt8>, _ b: SIMD3<UInt8>, _ t: Float) -> SIMD3<UInt8> {
    let c = SIMD3<Float>(a) + (SIMD3<Float>(b) - SIMD3<Float>(a)) * max(0, min(1, t))
    return SIMD3<UInt8>(c, rounding: .toNearestOrEven)
}
