import Foundation

extension Volume {
    /// Nudges the camera pose so that the new depth image lands on the surface fused so far.
    /// Returns nil when there is too little overlap to say anything.
    func refine(_ frame: DepthFrame, from start: Pose, iterations: Int = 8, samples: Int = 4000, hold: Double = 1) -> Pose? {
        let step = max(1, Int((Double(frame.width * frame.height) / Double(samples)).squareRoot().rounded()))
        let normals = frame.normals()
        var points: [(p: Vec3, n: Vec3)] = []
        for v in stride(from: step / 2, to: frame.height, by: step) {
            for u in stride(from: step / 2, to: frame.width, by: step) {
                let i = v * frame.width + u, n = normals[i]
                guard n != .zero else { continue }
                let p = frame.cameraPoint(u, v, frame.depth[i])
                if -dot(n, normalize(p)) > 0.35 { points.append((p, n)) }
            }
        }
        guard points.count > 150 else { return nil }
        let pivot = points.reduce(Vec3.zero) { $0 + start.apply($1.p) } / Float(points.count)
        var turn = Vec3.zero, move = Vec3.zero, pose = start
        for _ in 0..<iterations {
            var A = [Double](repeating: 0, count: 36), b = [Double](repeating: 0, count: 6), used = 0
            for (p, n) in points {
                let q = pose.apply(p)
                if let region, !region.contains(q) { continue }
                guard let s = sample(q), abs(s.distance) < truncation * 0.7 else { continue }
                // Only compare places that both views saw face on. Past the horizon the field is a guess, and it drags the pose along.
                let g = normalize(s.gradient)
                guard dot(g, pose.rotate(n)) > 0.75 else { continue }
                used += 1
                let e = s.distance, a = abs(e), w = Double(a < 0.004 ? 1 : 0.004 / a) // outliers count less
                let r = cross(q - pivot, g)
                let J = [Double(r.x), Double(r.y), Double(r.z), Double(g.x), Double(g.y), Double(g.z)]
                for i in 0..<6 {
                    b[i] -= w * J[i] * Double(e)
                    for j in i..<6 { A[i * 6 + j] += w * J[i] * J[j] }
                }
            }
            guard used > max(120, points.count / 6) else { return nil }
            let total = [turn.x, turn.y, turn.z, move.x, move.y, move.z]
            for i in 0..<6 {
                for j in 0..<i { A[i * 6 + j] = A[j * 6 + i] }
                // What the shape cannot pin down (sliding along a wall, turning a pillar) stays where ARKit put it.
                let h = Double(used) * hold * (i < 3 ? 0.02 : 0.03)
                A[i * 6 + i] += h
                b[i] -= h * Double(total[i])
            }
            guard let x = solve(&A, &b) else { return nil }
            let w = Vec3(Float(x[0]), Float(x[1]), Float(x[2])), t = Vec3(Float(x[3]), Float(x[4]), Float(x[5]))
            turn += w; move += t
            let r = Pose(rotation: w, translation: .zero)
            pose = Pose(x: r.x, y: r.y, z: r.z, t: pivot - r.rotate(pivot) + t) * pose
            if length(t) < 0.0001 && length(w) < 0.0001 { break }
        }
        return pose
    }
}

/// Keeps the phone's position true to what was already scanned.
/// ARKit drifts by a centimetre or two over a full circle, and people sway: without this the last side does not meet the first.
public struct Tracker {
    /// What has to be added to ARKit's pose.
    public private(set) var correction = Pose()
    public private(set) var rejected = 0
    /// Largest believable change between two frames.
    var maxStep: Float = 0.012, maxTurn: Float = 0.02

    public init() {}

    /// Returns the corrected pose of this frame. Call before fusing it.
    public mutating func track(_ frame: DepthFrame, in volume: Volume) -> Pose {
        let guess = correction * frame.pose
        guard volume.frames > 0, let better = volume.refine(frame, from: guess) else { return guess }
        let change = better * guess.inverse
        // Measured where the subject is, not at the world's origin.
        let at = guess.apply(Vec3(0, 0, -1)), moved = length(change.apply(at) - at)
        guard moved < maxStep, change.rotationAngle < maxTurn else { rejected += 1; return guess }
        correction = change * correction
        // The gyroscope knows the heading better than a round torso does: turns fade out, shifts stay.
        let pivot = correction.inverse.apply(at), turn = correction.rotationVector * 0.95, r = Pose(rotation: turn, translation: .zero)
        correction = Pose(x: r.x, y: r.y, z: r.z, t: at - r.rotate(pivot))
        return better
    }
}

/// Solves a small linear system by Gaussian elimination with pivoting.
func solve(_ A: inout [Double], _ b: inout [Double]) -> [Double]? {
    let n = b.count
    for c in 0..<n {
        var p = c
        for r in c..<n where abs(A[r * n + c]) > abs(A[p * n + c]) { p = r }
        guard abs(A[p * n + c]) > 1e-12 else { return nil }
        if p != c { for k in 0..<n { A.swapAt(p * n + k, c * n + k) }; b.swapAt(p, c) }
        for r in (c + 1)..<n {
            let f = A[r * n + c] / A[c * n + c]
            if f == 0 { continue }
            for k in c..<n { A[r * n + k] -= f * A[c * n + k] }
            b[r] -= f * b[c]
        }
    }
    var x = [Double](repeating: 0, count: n)
    for r in stride(from: n - 1, through: 0, by: -1) {
        var s = b[r]
        for k in (r + 1)..<max(n, r + 1) { s -= A[r * n + k] * x[k] }
        x[r] = s / A[r * n + r]
    }
    return x
}
