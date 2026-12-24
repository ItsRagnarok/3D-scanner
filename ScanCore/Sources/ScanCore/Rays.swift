import Foundation

/// Finds where rays meet a mesh, fast enough for thousands of rays.
public final class RayCaster {
    private struct Node { var lo, hi: Vec3; var first: Int32; var count: Int32 } // count 0: children at first and first + 1
    private let mesh: Mesh
    private var order: [Int32]
    private var nodes: [Node] = []

    public init(_ mesh: Mesh) {
        self.mesh = mesh
        order = (0..<Int32(mesh.triangleCount)).map { $0 }
        guard !order.isEmpty else { return }
        let mid = (0..<mesh.triangleCount).map { t -> Vec3 in let (a, b, c) = mesh.triangle(t); return (mesh.positions[a] + mesh.positions[b] + mesh.positions[c]) / 3 }
        nodes.append(Node(lo: .zero, hi: .zero, first: 0, count: 0))
        var todo = [(0, 0, order.count)]
        while let (n, s, e) = todo.popLast() {
            var lo = Vec3(repeating: .infinity), hi = -lo, cl = lo, ch = hi
            for i in s..<e {
                let (a, b, c) = mesh.triangle(Int(order[i]))
                for v in [a, b, c] { lo = pointwiseMin(lo, mesh.positions[v]); hi = pointwiseMax(hi, mesh.positions[v]) }
                cl = pointwiseMin(cl, mid[Int(order[i])]); ch = pointwiseMax(ch, mid[Int(order[i])])
            }
            let span = ch - cl, axis = span.x > span.y ? (span.x > span.z ? 0 : 2) : (span.y > span.z ? 1 : 2), cut = (cl[axis] + ch[axis]) / 2
            if e - s <= 4 || span[axis] <= 0 { nodes[n] = Node(lo: lo, hi: hi, first: Int32(s), count: Int32(e - s)); continue }
            var i = s, j = e - 1
            while i <= j { if mid[Int(order[i])][axis] < cut { i += 1 } else { order.swapAt(i, j); j -= 1 } }
            if i == s || i == e { i = (s + e) / 2 }
            let k = nodes.count
            nodes.append(Node(lo: .zero, hi: .zero, first: 0, count: 0)); nodes.append(Node(lo: .zero, hi: .zero, first: 0, count: 0))
            nodes[n] = Node(lo: lo, hi: hi, first: Int32(k), count: 0)
            todo.append((k, s, i)); todo.append((k + 1, i, e))
        }
    }

    /// Distance to the first surface along a unit direction. With `leaving`, only surfaces seen from behind count.
    public func hit(_ o: Vec3, _ d: Vec3, leaving: Bool = false) -> Float? { spot(o, d, leaving: leaving)?.distance }

    /// The same, with the triangle and the place inside it.
    public func spot(_ o: Vec3, _ d: Vec3, leaving: Bool = false) -> (distance: Float, triangle: Int, u: Float, v: Float)? {
        guard !nodes.isEmpty else { return nil }
        var found = (0, Float(0), Float(0))
        let inv = Vec3(1 / d.x, 1 / d.y, 1 / d.z)
        var best = Float.infinity, stack: [Int32] = [0]
        while let k = stack.popLast() {
            let n = nodes[Int(k)], a = (n.lo - o) * inv, b = (n.hi - o) * inv, lo = pointwiseMin(a, b), hi = pointwiseMax(a, b)
            let near = max(lo.x, lo.y, lo.z, 0), far = min(hi.x, hi.y, hi.z, best)
            if near > far { continue }
            if n.count == 0 { stack.append(n.first); stack.append(n.first + 1); continue }
            for i in n.first..<(n.first + n.count) {
                let (a, b, c) = mesh.triangle(Int(order[Int(i)])), p = mesh.positions[a], e1 = mesh.positions[b] - p, e2 = mesh.positions[c] - p, h = cross(d, e2), det = dot(e1, h)
                if abs(det) < 1e-16 || (leaving && det > 0) { continue }
                let s = (o - p) / det, u = dot(s, h)
                if u < 0 || u > 1 { continue }
                let q = cross(s, e1), v = dot(d, q)
                if v < 0 || u + v > 1 { continue }
                let t = dot(e2, q)
                if t > 1e-7, t < best { best = t; found = (Int(order[Int(i)]), u, v) }
            }
        }
        return best.isFinite ? (best, found.0, found.1, found.2) : nil
    }
}

extension Mesh {
    /// How thin the thin parts are: the thickness that only one sample in twenty-five falls below.
    public func thinnest(samples: Int = 3000) -> Float? {
        guard triangleCount > 0 else { return nil }
        // Picks triangles by area, so a crowd of tiny ones does not decide.
        var reach = [Double](repeating: 0, count: triangleCount), total = 0.0
        for t in 0..<triangleCount {
            let (a, b, c) = triangle(t)
            total += Double(length(cross(positions[b] - positions[a], positions[c] - positions[a])))
            reach[t] = total
        }
        let rays = RayCaster(self), count = samples
        var pick = [Int](repeating: 0, count: count), at = 0
        for i in 0..<count {
            let goal = (Double(i) + 0.5) / Double(count) * total
            while at < triangleCount - 1, reach[at] < goal { at += 1 }
            pick[i] = at
        }
        var found = [Float](repeating: .infinity, count: count)
        found.withUnsafeMutableBufferPointer { out in
            let out = out.baseAddress!
            parallel(count) { i in
                let (a, b, c) = triangle(pick[i]), n = normalize(cross(positions[b] - positions[a], positions[c] - positions[a]))
                let p = (positions[a] + positions[b] + positions[c]) / 3
                if let t = rays.hit(p - n * 1e-5, -n, leaving: true) { out[i] = t }
            }
        }
        let real = found.filter(\.isFinite).sorted()
        return real.isEmpty ? nil : real[real.count / 25]
    }
}
