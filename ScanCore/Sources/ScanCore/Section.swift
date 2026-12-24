import Foundation

public struct Outline: Sendable {
    public var points: [SIMD2<Float>]
    public var closed: Bool
    public var length: Float {
        guard points.count > 1 else { return 0 }
        return zip(points, points.dropFirst()).reduce(0) { $0 + (($1.1 - $1.0) * ($1.1 - $1.0)).sum().squareRoot() }
    }
}

public enum Side: Int, CaseIterable, Sendable {
    case front, side, top

    /// Page coordinates (right, up) and depth of a point in this view.
    public func project(_ p: Vec3) -> (SIMD2<Float>, Float) {
        switch self {
        case .front: return (SIMD2(p.x, p.y), p.z)
        case .side: return (SIMD2(-p.z, p.y), p.x)
        case .top: return (SIMD2(p.x, -p.z), p.y)
        }
    }
    var axis: Axis { [.z, .x, .y][rawValue] }
}

extension Mesh {
    /// Lines where the mesh crosses a plane facing the given side. A floor plan is `.top` at about one metre.
    public func section(_ side: Side, at: Float) -> [Outline] {
        let i = side.axis.rawValue
        var links: [UInt64: [UInt64]] = [:], place: [UInt64: SIMD2<Float>] = [:]
        let d = positions.map { p -> Float in let v = p[i] - at; return v == 0 ? 1e-9 : v }
        func cross(_ a: Int, _ b: Int) -> UInt64 {
            let lo = min(a, b), hi = max(a, b), k = UInt64(lo) << 32 | UInt64(hi)
            if place[k] == nil { place[k] = side.project(positions[lo] + (positions[hi] - positions[lo]) * (d[lo] / (d[lo] - d[hi]))).0 }
            return k
        }
        var order: [UInt64] = []
        for t in 0..<triangleCount {
            let (a, b, c) = triangle(t)
            let cuts = [(a, b), (b, c), (c, a)].filter { (d[$0.0] > 0) != (d[$0.1] > 0) }
            guard cuts.count == 2 else { continue }
            let p = cross(cuts[0].0, cuts[0].1), q = cross(cuts[1].0, cuts[1].1)
            links[p, default: []].append(q); links[q, default: []].append(p)
            order.append(p); order.append(q)
        }
        var out: [Outline] = []
        func walk(_ start: UInt64) {
            var line = [place[start]!], at = start
            while let n = links[at]?.popLast() {
                if let j = links[n]?.firstIndex(of: at) { links[n]!.remove(at: j) }
                at = n
                if n == start { out.append(Outline(points: line, closed: true)); return }
                line.append(place[n]!)
            }
            if line.count > 1 { out.append(Outline(points: line, closed: false)) }
        }
        for k in order where links[k]?.count == 1 { walk(k) }
        for k in order where links[k]?.isEmpty == false { walk(k) }
        return out
    }
}

extension Outline {
    /// Drops points that add nothing beyond `tolerance` metres (Douglas and Peucker).
    public func simplified(_ tolerance: Float) -> Outline {
        guard points.count > 3 else { return self }
        var keep = [Bool](repeating: false, count: points.count), todo = [(0, points.count - 1)]
        keep[0] = true; keep[points.count - 1] = true
        if closed { // split a loop at its farthest point first
            let far = points.indices.max { (points[$0] - points[0]).squared < (points[$1] - points[0]).squared }!
            keep[far] = true; todo = [(0, far), (far, points.count - 1)]
        }
        while let (a, b) = todo.popLast() {
            guard b > a + 1 else { continue }
            let p = points[a], e = points[b] - p, l = max(e.squared.squareRoot(), 1e-9)
            var far = a, best: Float = 0
            for i in (a + 1)..<b { let q = points[i] - p, dist = l > 1e-8 ? abs(e.x * q.y - e.y * q.x) / l : q.squared.squareRoot(); if dist > best { best = dist; far = i } }
            if best > tolerance { keep[far] = true; todo.append((a, far)); todo.append((far, b)) }
        }
        return Outline(points: points.indices.filter { keep[$0] }.map { points[$0] }, closed: closed)
    }
}

extension SIMD2 where Scalar == Float { var squared: Float { x * x + y * y } }
