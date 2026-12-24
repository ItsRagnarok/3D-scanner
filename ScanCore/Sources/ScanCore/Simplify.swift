import Foundation

private struct Quadric {
    var a = SIMD4<Double>.zero, b = SIMD4<Double>.zero, c = SIMD2<Double>.zero // xx xy xz xw | yy yz yw zz | zw ww

    init() {}
    init(plane n: SIMD3<Double>, _ d: Double, weight w: Double) {
        a = SIMD4(n.x * n.x, n.x * n.y, n.x * n.z, n.x * d) * w
        b = SIMD4(n.y * n.y, n.y * n.z, n.y * d, n.z * n.z) * w
        c = SIMD2(n.z * d, d * d) * w
    }
    static func + (l: Quadric, r: Quadric) -> Quadric { var q = l; q.a += r.a; q.b += r.b; q.c += r.c; return q }
    func error(_ p: SIMD3<Double>) -> Double {
        let x = p.x, y = p.y, z = p.z
        var s = x * x * a.x + 2 * x * y * a.y
        s += 2 * x * z * a.z + 2 * x * a.w
        s += y * y * b.x + 2 * y * z * b.y
        s += 2 * y * b.z + z * z * b.w
        s += 2 * z * c.x + c.y
        return s
    }
    /// The point where the error is smallest, if there is a single one.
    var best: SIMD3<Double>? {
        let m00 = b.x * b.w - b.y * b.y, m01 = a.z * b.y - a.y * b.w, m02 = a.y * b.y - a.z * b.x
        let det = a.x * m00 + a.y * m01 + a.z * m02
        guard abs(det) > 1e-9 * max(1e-30, pow(a.x + b.x + b.w, 3)) else { return nil }
        let m11 = a.x * b.w - a.z * a.z, m12 = a.y * a.z - a.x * b.y, m22 = a.x * b.x - a.y * a.y
        let r = SIMD3(-a.w, -b.z, -c.x)
        return SIMD3(m00 * r.x + m01 * r.y + m02 * r.z, m01 * r.x + m11 * r.y + m12 * r.z, m02 * r.x + m12 * r.y + m22 * r.z) / det
    }
}

private struct Collapse { var cost: Double; var a, b: Int32; var stamp: Int32; var p: SIMD3<Float> }

private struct Heap {
    var items: [Collapse] = []
    mutating func push(_ c: Collapse) {
        items.append(c)
        var i = items.count - 1
        while i > 0, items[(i - 1) / 2].cost > c.cost { items[i] = items[(i - 1) / 2]; i = (i - 1) / 2 }
        items[i] = c
    }
    mutating func pop() -> Collapse? {
        guard let top = items.first else { return nil }
        let last = items.removeLast()
        if items.isEmpty { return top }
        var i = 0
        while true {
            var k = i * 2 + 1
            if k >= items.count { break }
            if k + 1 < items.count, items[k + 1].cost < items[k].cost { k += 1 }
            if items[k].cost >= last.cost { break }
            items[i] = items[k]; i = k
        }
        items[i] = last
        return top
    }
}

extension Mesh {
    /// Fewer triangles, same shape: joins the edges that change the surface least (Garland and Heckbert). A closed mesh stays closed.
    public func simplified(to target: Int) -> Mesh {
        guard triangleCount > target, target > 3 else { return self }
        let origin = bounds.center, size = max(length(bounds.size), 1e-9)
        var pos = positions.map { ($0 - origin) / size }, col = colors
        let colored = colors.count == positions.count, n = pos.count
        var tri = indices.map(Int32.init), alive = [Bool](repeating: true, count: triangleCount), count = triangleCount
        var quad = [Quadric](repeating: Quadric(), count: n), around = [[Int32]](repeating: [], count: n), stamp = [Int32](repeating: 0, count: n)
        func d(_ p: SIMD3<Float>) -> SIMD3<Double> { SIMD3<Double>(p) }
        for t in 0..<count {
            let v = [Int(tri[t * 3]), Int(tri[t * 3 + 1]), Int(tri[t * 3 + 2])], f = cross(pos[v[1]] - pos[v[0]], pos[v[2]] - pos[v[0]]), l = length(f)
            for i in v { around[i].append(Int32(t)) }
            guard l > 0 else { continue }
            let m = d(f / l), q = Quadric(plane: m, -(m * d(pos[v[0]])).sum(), weight: Double(l))
            for i in v { quad[i] = quad[i] + q }
        }
        // Walls standing on the rim keep openings from creeping.
        for (a, b) in rim() {
            let a = Int(a), b = Int(b), e = pos[b] - pos[a]
            guard let t = around[a].first(where: { t in (0..<3).contains { Int(tri[Int(t) * 3 + $0]) == b } }) else { continue }
            let v = (0..<3).map { pos[Int(tri[Int(t) * 3 + $0])] }, w = normalize(cross(e, cross(v[1] - v[0], v[2] - v[0])))
            guard length(w) > 0.5 else { continue }
            let q = Quadric(plane: d(w), -(d(w) * d(pos[a])).sum(), weight: Double(dot(e, e)) * 20)
            quad[a] = quad[a] + q; quad[b] = quad[b] + q
        }
        func propose(_ a: Int, _ b: Int) -> Collapse {
            let q = quad[a] + quad[b], pa = pos[a], pb = pos[b], mid = (pa + pb) / 2, e = pb - pa, reach = dot(e, e)
            var p = mid, cost = q.error(d(mid))
            for o in [pa, pb] { let c = q.error(d(o)); if c < cost { cost = c; p = o } }
            if let s = q.best {
                let o = SIMD3<Float>(s), off = o - mid
                if dot(off, off) < reach * 4 { let c = q.error(s); if c < cost { cost = c; p = o } }
            }
            // On flat ground every collapse is free; prefer the short edges.
            return Collapse(cost: max(0, cost) + Double(reach) * 1e-9, a: Int32(a), b: Int32(b), stamp: stamp[a] &+ stamp[b], p: p)
        }
        var heap = Heap()
        heap.items.reserveCapacity(count * 2)
        for t in 0..<count {
            for e in 0..<3 {
                let a = Int(tri[t * 3 + e]), b = Int(tri[t * 3 + (e + 1) % 3])
                if a < b || !around[b].contains(where: { s in s != t && (0..<3).contains { Int(tri[Int(s) * 3 + $0]) == a } }) { heap.push(propose(a, b)) }
            }
        }
        func ring(_ v: Int) -> Set<Int32> {
            var s = Set<Int32>()
            for t in around[v] { for k in 0..<3 { s.insert(tri[Int(t) * 3 + k]) } }
            s.remove(Int32(v))
            return s
        }
        while count > target, let c = heap.pop() {
            let a = Int(c.a), b = Int(c.b)
            guard c.stamp == stamp[a] &+ stamp[b], !around[a].isEmpty, !around[b].isEmpty else { continue }
            let shared = around[a].filter { t in (0..<3).contains { Int(tri[Int(t) * 3 + $0]) == b } }
            // Joining must not pinch the surface.
            guard !shared.isEmpty, shared.count <= 2, ring(a).intersection(ring(b)).count == shared.count else { continue }
            var flips = false
            for (v, _) in [(a, b), (b, a)] {
                for t in around[v] where !shared.contains(t) {
                    var q = [pos[Int(tri[Int(t) * 3])], pos[Int(tri[Int(t) * 3 + 1])], pos[Int(tri[Int(t) * 3 + 2])]]
                    let old = cross(q[1] - q[0], q[2] - q[0])
                    for k in 0..<3 where Int(tri[Int(t) * 3 + k]) == v { q[k] = c.p }
                    let new = cross(q[1] - q[0], q[2] - q[0])
                    if dot(old, new) <= 0.2 * length(old) * length(new) { flips = true; break }
                }
                if flips { break }
            }
            if flips { continue }
            if colored {
                let la = length(c.p - pos[a]), lb = length(c.p - pos[b])
                col[a] = blend(col[a], col[b], la + lb > 0 ? la / (la + lb) : 0.5)
            }
            pos[a] = c.p; quad[a] = quad[a] + quad[b]
            for t in shared {
                alive[Int(t)] = false; count -= 1
                for k in 0..<3 { let v = Int(tri[Int(t) * 3 + k]); if v != b { around[v].removeAll { $0 == t } } }
            }
            for t in around[b] where !shared.contains(t) {
                for k in 0..<3 where Int(tri[Int(t) * 3 + k]) == b { tri[Int(t) * 3 + k] = Int32(a) }
                around[a].append(t)
            }
            around[b] = []
            stamp[a] &+= 1 << 8
            for v in ring(a) { heap.push(propose(a, Int(v))) }
        }
        var out = Mesh(positions: pos.map { $0 * size + origin }, colors: col, indices: [])
        out.indices.reserveCapacity(count * 3)
        for t in 0..<alive.count where alive[t] { out.indices += [UInt32(tri[t * 3]), UInt32(tri[t * 3 + 1]), UInt32(tri[t * 3 + 2])] }
        out.compact()
        return out
    }
}

extension Mesh {
    /// Splits every triangle in four, for detail finer than the mesh could hold. Shapes stay the same until something moves the new points.
    public func subdivided() -> Mesh {
        var out = self, middle = [UInt64: UInt32](minimumCapacity: indices.count / 2)
        let colored = colors.count == positions.count
        out.indices.removeAll(keepingCapacity: true)
        out.indices.reserveCapacity(indices.count * 4)
        func mid(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let k = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let m = middle[k] { return m }
            let m = UInt32(out.positions.count)
            out.positions.append((positions[Int(a)] + positions[Int(b)]) / 2)
            if colored { out.colors.append(blend(colors[Int(a)], colors[Int(b)], 0.5)) }
            middle[k] = m
            return m
        }
        for t in 0..<triangleCount {
            let a = indices[t * 3], b = indices[t * 3 + 1], c = indices[t * 3 + 2], ab = mid(a, b), bc = mid(b, c), ca = mid(c, a)
            out.indices += [a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca]
        }
        return out
    }
}
