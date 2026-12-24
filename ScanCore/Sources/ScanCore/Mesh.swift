import Foundation

/// Triangle mesh in metres, y up, counter-clockwise from outside.
public struct Mesh: Sendable {
    public var positions: [Vec3]
    /// One colour a vertex, or empty.
    public var colors: [SIMD3<UInt8>]
    public var indices: [UInt32]

    public init(positions: [Vec3] = [], colors: [SIMD3<UInt8>] = [], indices: [UInt32] = []) {
        self.positions = positions; self.colors = colors; self.indices = indices
    }

    public var triangleCount: Int { indices.count / 3 }
    public var isEmpty: Bool { indices.isEmpty }

    @inlinable public func triangle(_ t: Int) -> (Int, Int, Int) {
        (Int(indices[t * 3]), Int(indices[t * 3 + 1]), Int(indices[t * 3 + 2]))
    }

    public var bounds: Bounds {
        guard var lo = positions.first else { return Bounds(min: .zero, max: .zero) }
        var hi = lo
        for p in positions { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
        return Bounds(min: lo, max: hi)
    }

    /// Smooth normals, weighted by triangle area.
    public func normals() -> [Vec3] {
        var n = [Vec3](repeating: .zero, count: positions.count)
        for t in 0..<triangleCount {
            let (a, b, c) = triangle(t), f = cross(positions[b] - positions[a], positions[c] - positions[a])
            n[a] += f; n[b] += f; n[c] += f
        }
        for i in 0..<n.count { n[i] = normalize(n[i]) }
        return n
    }

    public var area: Double {
        var s = 0.0
        for t in 0..<triangleCount {
            let (a, b, c) = triangle(t)
            s += Double(length(cross(positions[b] - positions[a], positions[c] - positions[a])))
        }
        return s / 2
    }

    /// Cubic metres; meaningful once the mesh is closed.
    public var volume: Double {
        let o = bounds.center
        var s = 0.0
        for t in 0..<triangleCount {
            let (a, b, c) = triangle(t)
            s += Double(dot(positions[a] - o, cross(positions[b] - o, positions[c] - o)))
        }
        return s / 6
    }

    public func transformed(scale: Float = 1, offset: Vec3 = .zero) -> Mesh {
        var m = self
        for i in 0..<m.positions.count { m.positions[i] = m.positions[i] * scale + offset }
        return m
    }

    public mutating func append(_ m: Mesh) {
        let base = UInt32(positions.count)
        if colors.count == positions.count && m.colors.count == m.positions.count { colors += m.colors }
        else if !colors.isEmpty { colors += Array(repeating: SIMD3(200, 200, 200), count: m.positions.count) }
        positions += m.positions
        indices += m.indices.map { $0 + base }
    }

    /// Drops vertices that no triangle uses and triangles that repeat a vertex.
    public mutating func compact() {
        var map = [Int32](repeating: -1, count: positions.count), p: [Vec3] = [], c: [SIMD3<UInt8>] = [], idx: [UInt32] = []
        idx.reserveCapacity(indices.count)
        let colored = colors.count == positions.count
        for t in 0..<triangleCount {
            let (a, b, d) = triangle(t)
            if a == b || b == d || a == d { continue }
            for v in [a, b, d] {
                if map[v] < 0 { map[v] = Int32(p.count); p.append(positions[v]); if colored { c.append(colors[v]) } }
                idx.append(UInt32(map[v]))
            }
        }
        positions = p; colors = c; indices = idx
    }

    /// Joins vertices that sit in the same place, for example after loading an STL.
    public mutating func weld(tolerance: Float = 1e-6) {
        var seen: [SIMD3<Int64>: UInt32] = [:], map = [UInt32](repeating: 0, count: positions.count)
        for (i, p) in positions.enumerated() {
            let k = SIMD3<Int64>(Int64((p.x / tolerance).rounded()), Int64((p.y / tolerance).rounded()), Int64((p.z / tolerance).rounded()))
            if let j = seen[k] { map[i] = j } else { seen[k] = UInt32(i); map[i] = UInt32(i) }
        }
        for i in 0..<indices.count { indices[i] = map[Int(indices[i])] }
        compact()
    }

    // MARK: Openings

    /// Directed edges that have no partner: the rim of every opening, in the direction of the triangle that owns it.
    func rim() -> [(UInt32, UInt32)] {
        var count = [UInt64: Int32](minimumCapacity: indices.count)
        for t in 0..<triangleCount {
            for e in 0..<3 {
                let a = indices[t * 3 + e], b = indices[t * 3 + (e + 1) % 3]
                if a < b { count[UInt64(a) << 32 | UInt64(b), default: 0] += 1 } else { count[UInt64(b) << 32 | UInt64(a), default: 0] -= 1 }
            }
        }
        var out: [(UInt32, UInt32)] = []
        for (k, n) in count where n != 0 {
            let a = UInt32(k >> 32), b = UInt32(k & 0xFFFF_FFFF)
            for _ in 0..<abs(n) { out.append(n > 0 ? (a, b) : (b, a)) }
        }
        return out.sorted { $0 < $1 } // dictionaries have no order: keep results repeatable
    }

    /// Openings as closed loops of vertices.
    public func openings() -> [[UInt32]] {
        var from: [UInt32: [UInt32]] = [:]
        let rim = rim()
        for (a, b) in rim { from[a, default: []].append(b) }
        var loops: [[UInt32]] = []
        for (start, _) in rim {
            while from[start]?.isEmpty == false {
                // Walk until we come back; pinch points are cut off as loops of their own.
                var path: [UInt32] = [start], place: [UInt32: Int] = [start: 0]
                var v = start
                while let n = from[v]?.popLast() {
                    if let i = place[n] {
                        let loop = Array(path[i...])
                        if loop.count >= 3 { loops.append(loop) }
                        for q in path[(i + 1)...] { place[q] = nil }
                        path.removeSubrange((i + 1)...)
                        v = n
                        if i == 0 { break }
                    } else {
                        place[n] = path.count; path.append(n); v = n
                    }
                }
                if v != start { break }
            }
        }
        return loops
    }

    /// True when every edge has a partner, which is what a slicer needs.
    public var isClosed: Bool { !isEmpty && rim().isEmpty }

    // MARK: Pieces

    /// A piece number for each vertex, and how many triangles each piece has.
    func pieces() -> (label: [Int], triangles: [Int]) {
        var parent = Array(0..<positions.count)
        func root(_ i: Int) -> Int { var r = i; while parent[r] != r { parent[r] = parent[parent[r]]; r = parent[r] }; return r }
        for t in 0..<triangleCount {
            let (a, b, c) = triangle(t), ra = root(a)
            parent[root(b)] = ra
            parent[root(c)] = root(ra)
        }
        var number = [Int](repeating: -1, count: positions.count), label = number, size: [Int] = []
        for i in 0..<positions.count {
            let r = root(i)
            if number[r] < 0 { number[r] = size.count; size.append(0) }
            label[i] = number[r]
        }
        for t in 0..<triangleCount { size[label[Int(indices[t * 3])]] += 1 }
        return (label, size)
    }

    /// Removes floating crumbs: pieces smaller than `share` of the largest one.
    public mutating func removeCrumbs(share: Double = 0.05) {
        let (label, size) = pieces()
        guard let big = size.max() else { return }
        let least = max(1, Int(Double(big) * share))
        var kept: [UInt32] = []
        kept.reserveCapacity(indices.count)
        for t in 0..<triangleCount where size[label[Int(indices[t * 3])]] >= least {
            kept.append(contentsOf: indices[(t * 3)..<(t * 3 + 3)])
        }
        indices = kept
        compact()
    }
}

@inlinable func pointwiseMin(_ a: Vec3, _ b: Vec3) -> Vec3 { Vec3(Swift.min(a.x, b.x), Swift.min(a.y, b.y), Swift.min(a.z, b.z)) }
@inlinable func pointwiseMax(_ a: Vec3, _ b: Vec3) -> Vec3 { Vec3(Swift.max(a.x, b.x), Swift.max(a.y, b.y), Swift.max(a.z, b.z)) }
