import Foundation

/// Finds the fine relief that the depth sensor blurs away (folds, edges, lettering).
/// Each point of the LiDAR surface may slide a few millimetres along its normal, to where the photos agree best on what is there.
public enum Relief {
    /// - Parameters:
    ///   - reach: how far a point may move.
    ///   - spacing: distance between the samples of the little patch that is compared, about one photo pixel on the surface.
    public static func carve(_ mesh: Mesh, photos: [Photo], load: (Int) -> Pixels?, reach: Float, spacing: Float, slack: Float) -> (mesh: Mesh, moved: Double) {
        guard photos.count > 3, !mesh.isEmpty else { return (mesh, 0) }
        let normals = mesh.normals(), n = mesh.positions.count
        var views: [(Photo, Gray, DepthMap)] = []
        for (i, p) in photos.enumerated() { if let im = load(i) { let g = im.gray(width: im.width); views.append((p.scaled(width: g.width), g, DepthMap(mesh, p.scaled(width: 480)))) } }
        let steps = 17, half = steps / 2, side = 7
        var shift = [Float](repeating: 0, count: n), trust = [Float](repeating: 0, count: n)
        shift.withUnsafeMutableBufferPointer { shift in
            trust.withUnsafeMutableBufferPointer { trust in
                let shift = shift.baseAddress!, trust = trust.baseAddress!, chunk = 256
                parallel((n + chunk - 1) / chunk) { c in
                    var ref = [Float](repeating: 0, count: side * side), other = ref
                    for i in (c * chunk)..<min(n, (c + 1) * chunk) {
                        let p = mesh.positions[i], nv = normals[i]
                        // The most frontal, nearest view leads; the others must see the spot from a different place.
                        var best: [(score: Float, view: Int)] = []
                        for (k, v) in views.enumerated() {
                            let d = v.0.pose.t - p, l = length(d), cosine = dot(d, nv) / l
                            if cosine > 0.5, v.2.sees(p, slack: slack) { best.append((cosine / l, k)) }
                        }
                        guard best.count >= 3 else { continue }
                        best.sort { $0.score > $1.score }
                        let lead = views[best[0].view], eye = normalize(lead.0.pose.t - p)
                        let helpers = best.dropFirst().filter { let a = dot(normalize(views[$0.view].0.pose.t - p), eye); return a < 0.995 && a > 0.75 }.prefix(5)
                        guard helpers.count >= 2 else { continue }
                        let u = normalize(abs(nv.y) < 0.9 ? cross(Vec3(0, 1, 0), nv) : cross(Vec3(1, 0, 0), nv)) * spacing, w = cross(nv, u)
                        func patch(_ v: (Photo, Gray, DepthMap), _ center: Vec3, _ out: inout [Float]) -> Bool {
                            var m: Float = 0, k = 0
                            for b in 0..<side { for a in 0..<side {
                                let q = v.0.project(center + u * Float(a - side / 2) + w * Float(b - side / 2))
                                guard q.z > 0.05, let s = bilinear(v.1, q.x, q.y) else { return false }
                                out[k] = s.value; m += s.value; k += 1
                            } }
                            m /= Float(k)
                            var e: Float = 0
                            for j in 0..<k { out[j] -= m; e += out[j] * out[j] }
                            guard e > Float(k) * 9 else { return false } // a plain wall says nothing
                            e = 1 / e.squareRoot()
                            for j in 0..<k { out[j] *= e }
                            return true
                        }
                        var score = [Float](repeating: -1, count: steps)
                        for s in 0..<steps {
                            let at = p + nv * (Float(s - half) / Float(half) * reach)
                            guard patch(lead, at, &ref) else { continue }
                            var sum: Float = 0, count: Float = 0
                            for h in helpers where patch(views[h.view], at, &other) { var d: Float = 0; for j in 0..<ref.count { d += ref[j] * other[j] }; sum += max(0, d); count += 1 }
                            if count >= 2 { score[s] = sum / count }
                        }
                        guard let top = score.indices.max(by: { score[$0] < score[$1] }), top > 0, top < steps - 1, score[top] > 0.75 else { continue }
                        let a = score[top - 1], b = score[top], d = score[top + 1], bend = a - 2 * b + d
                        guard a > -1, d > -1, bend < 0 else { continue }
                        // A sharp peak well above the rest is believable; a broad or double one is not.
                        var rival: Float = 0
                        for s in 0..<steps where abs(s - top) > 2 { rival = max(rival, score[s]) }
                        let clear = b - rival
                        guard clear > 0.02 else { continue }
                        shift[i] = (Float(top - half) + 0.5 * (a - d) / bend) / Float(half) * reach
                        trust[i] = min(1, clear * 6) * (b - 0.6) * 2.5
                    }
                }
            }
        }
        // Neighbours settle on a common answer; points without one follow those around them.
        var sum = [Float](repeating: 0, count: n), weight = sum, now = shift
        let moved = Double(trust.filter { $0 > 0 }.count) / Double(n)
        // Lone outliers first: compare with the neighbours' trusted average.
        for pass in 0..<14 {
            for i in 0..<n { sum[i] = 0; weight[i] = 0 }
            for t in 0..<mesh.triangleCount {
                let (a, b, c) = mesh.triangle(t)
                for (i, j) in [(a, b), (b, c), (c, a)] { sum[i] += now[j]; sum[j] += now[i]; weight[i] += 1; weight[j] += 1 }
            }
            for i in 0..<n where weight[i] > 0 {
                let around = sum[i] / weight[i]
                var t = trust[i]
                if pass > 2, abs(shift[i] - around) > reach * 0.35 { t *= 0.1 }
                let pull: Float = 0.9
                now[i] = (shift[i] * t + around * pull) / (t + pull)
            }
        }
        var out = mesh
        for i in 0..<n { out.positions[i] += normals[i] * now[i] }
        return (out, moved)
    }
}

extension Relief {
    /// The whole way from the sensor's surface to the fine one, lining up the photos before each round.
    /// Two wide rounds take out the errors that a depth sensor repeats in every frame, which no amount of averaging removes;
    /// the next ones bring out ever smaller relief.
    /// - Parameter load: pixels of a photo, `detailed` for the comparison and small for lining up.
    public static func refine(_ mesh: Mesh, photos: inout [Photo], reach: Float, pixel: Float, slack: Float, load: (_ photo: Int, _ detailed: Bool) -> Pixels?, progress: (Double) -> Void = { _ in }) -> Mesh {
        var m = mesh
        let rounds: [(reach: Float, pixel: Float)] = [(2.3, 2.6), (2.3, 2.6), (1, 1.2), (0.5, 0.9)]
        for (i, r) in rounds.enumerated() {
            progress(Double(i) / Double(rounds.count))
            Align.run(&photos, on: m, slack: slack, load: { load($0, false) }, iterations: i == 0 ? 24 : 12)
            m = carve(m, photos: photos, load: { load($0, true) }, reach: reach * r.reach, spacing: pixel * r.pixel, slack: slack).mesh
        }
        return m
    }
}
