import Foundation

/// A texture that carries the vertex colours, for formats and viewers that only understand pictures (USDZ in AR).
public struct Atlas: Sendable {
    public var side: Int
    public var rgba: [UInt8]
    /// One coordinate for each corner of each triangle, v pointing down.
    public var uv: [SIMD2<Float>]
}

extension Mesh {
    public func atlas() -> Atlas {
        // Each triangle gets its own 4 × 4 square, filled past its edge so neighbours never bleed in.
        let cell = 4, perRow = max(1, Int(Double(triangleCount).squareRoot().rounded(.up))), side = perRow * cell
        var out = Atlas(side: side, rgba: Array(repeating: 255, count: side * side * 4), uv: [])
        out.uv.reserveCapacity(indices.count)
        for t in 0..<triangleCount {
            let (a, b, c) = triangle(t), x = t % perRow * cell, y = t / perRow * cell
            let ca = SIMD3<Float>(colors[a]), cb = SIMD3<Float>(colors[b]) - ca, cc = SIMD3<Float>(colors[c]) - ca
            for j in 0..<cell {
                for i in 0..<cell {
                    let q = ca + cb * (Float(i) / 3) + cc * (Float(j) / 3), k = ((y + j) * side + x + i) * 4
                    for n in 0..<3 { out.rgba[k + n] = UInt8(max(0, min(255, q[n]))) }
                }
            }
            for (i, j) in [(0, 0), (3, 0), (0, 3)] { out.uv.append(SIMD2(Float(x + i) + 0.5, Float(y + j) + 0.5) / Float(side)) }
        }
        return out
    }
}
