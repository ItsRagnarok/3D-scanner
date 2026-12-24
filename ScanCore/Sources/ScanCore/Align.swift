import Foundation

/// Lines the photos up with the model and with each other: every spot on the surface should have the same colour in all of them
/// (after Zhou and Koltun, "Color map optimization").
public enum Align {
    /// Changes the poses and gains of `photos`. `load` gives the pixels of one photo.
    public static func run(_ photos: inout [Photo], on mesh: Mesh, slack: Float, load: (Int) -> Pixels?, iterations: Int = 24) {
        guard photos.count > 2, !mesh.isEmpty else { return }
        let normals = mesh.normals(), step = max(1, mesh.positions.count / 30_000), spots = Array(stride(from: 0, to: mesh.positions.count, by: step))
        var small: [Photo] = [], images: [(soft: Gray, sharp: Gray)] = [], keep: [Int] = [], seen: [[Int32]] = []
        for i in photos.indices {
            guard let px = load(i) else { continue }
            let g = px.gray(width: 960), p = photos[i].scaled(width: g.width), map = DepthMap(mesh, p.scaled(width: max(160, g.width / 3)))
            var list: [Int32] = []
            for (k, s) in spots.enumerated() {
                let q = mesh.positions[s], view = normalize(p.pose.t - q)
                if dot(view, normals[s]) > 0.45, map.sees(q, slack: slack) { list.append(Int32(k)) }
            }
            keep.append(i); small.append(p); images.append((g.blurred().blurred().blurred().blurred(), g.blurred())); seen.append(list)
        }
        guard small.count > 2 else { return }
        var gain = [Float](repeating: 1, count: small.count)
        let start = small.map(\.pose)
        for it in 0..<iterations {
            let soft = it < iterations / 2
            // What each spot looks like on average.
            var sum = [Float](repeating: 0, count: spots.count), weight = sum
            var got: [[Float]] = small.map { _ in [] }
            got.withUnsafeMutableBufferPointer { out in
                let out = out.baseAddress!
                parallel(small.count) { i in
                    let img = soft ? images[i].soft : images[i].sharp
                    out[i] = seen[i].map { k in
                        let q = small[i].project(mesh.positions[spots[Int(k)]])
                        return bilinear(img, q.x, q.y)?.value ?? -1
                    }
                }
            }
            for i in small.indices { for (j, k) in seen[i].enumerated() where got[i][j] >= 0 { sum[Int(k)] += got[i][j] * gain[i]; weight[Int(k)] += 1 } }
            for i in small.indices {
                var a: Float = 0, b: Float = 0
                for (j, k) in seen[i].enumerated() where got[i][j] > 4 && got[i][j] < 250 && weight[Int(k)] > 1 { a += sum[Int(k)] / weight[Int(k)]; b += got[i][j] }
                if b > 0 { gain[i] = max(0.4, min(2.5, a / b)) }
            }
            let mean = gain.reduce(0, +) / Float(gain.count)
            for i in gain.indices { gain[i] /= mean }
            let target = zip(sum, weight).map { $1 > 1 ? $0 / $1 : -1 }
            var poses = small.map(\.pose)
            poses.withUnsafeMutableBufferPointer { out in
                let out = out.baseAddress!
                parallel(small.count) { i in
                    let p = small[i], img = soft ? images[i].soft : images[i].sharp
                    var A = [Double](repeating: 0, count: 36), b = [Double](repeating: 0, count: 6), used = 0
                    guard let first = seen[i].first else { return }
                    let pivot = mesh.positions[spots[Int(first)]]
                    for k in seen[i] {
                        let want = target[Int(k)]
                        guard want >= 0 else { continue }
                        let at = mesh.positions[spots[Int(k)]], c = p.pose.applyInverse(at), z = -c.z
                        guard z > 0.05, let s = bilinear(img, c.x / z * p.fx + p.cx, -c.y / z * p.fy + p.cy) else { continue }
                        let e = s.value * gain[i] - want, w = Double(abs(e) < 8 ? 1 : 8 / abs(e))
                        // Moving the camera by (w, t) moves the point the other way.
                        let gx = s.dx * gain[i] * p.fx / z, gy = -s.dy * gain[i] * p.fy / z
                        let dc = Vec3(gx, gy, (gx * c.x + gy * c.y) / z), world = p.pose.rotate(dc)
                        let r = cross(at - pivot, world)
                        let J = [-Double(r.x), -Double(r.y), -Double(r.z), -Double(world.x), -Double(world.y), -Double(world.z)]
                        used += 1
                        for m in 0..<6 { b[m] -= w * J[m] * Double(e); for n in m..<6 { A[m * 6 + n] += w * J[m] * J[n] } }
                    }
                    guard used > 200 else { return }
                    for m in 0..<6 { for n in 0..<m { A[m * 6 + n] = A[n * 6 + m] } }
                    for m in 0..<6 { A[m * 6 + m] *= 1.02; A[m * 6 + m] += Double(used) * (m < 3 ? 40 : 400) }
                    guard let x = solve(&A, &b) else { return }
                    let turn = Vec3(Float(x[0]), Float(x[1]), Float(x[2])), move = Vec3(Float(x[3]), Float(x[4]), Float(x[5]))
                    let r = Pose(rotation: turn, translation: .zero), next = Pose(x: r.x, y: r.y, z: r.z, t: pivot - r.rotate(pivot) + move) * p.pose
                    // A photo that wants to go far has locked on to the wrong thing.
                    if length(next.apply(Vec3(0, 0, -1)) - start[i].apply(Vec3(0, 0, -1))) < 0.03, (next * start[i].inverse).rotationAngle < 0.03 { out[i] = next }
                }
            }
            for i in small.indices { small[i].pose = poses[i] }
        }
        for (k, i) in keep.enumerated() { photos[i].pose = small[k].pose; photos[i].gain = Vec3(repeating: gain[k]) }
    }
}

@inline(__always) func bilinear(_ g: Gray, _ x: Float, _ y: Float) -> (value: Float, dx: Float, dy: Float)? {
    guard x >= 0, y >= 0, x < Float(g.width - 1), y < Float(g.height - 1) else { return nil }
    let i = Int(x), j = Int(y), u = x - Float(i), v = y - Float(j), k = j * g.width + i
    return g.v.withUnsafeBufferPointer { p in
        let q: Float = 1 / 128, a = Float(p[k]) * q, b = Float(p[k + 1]) * q, c = Float(p[k + g.width]) * q, d = Float(p[k + g.width + 1]) * q
        return ((a * (1 - u) + b * u) * (1 - v) + (c * (1 - u) + d * u) * v, (b - a) * (1 - v) + (d - c) * v, (c - a) * (1 - u) + (d - b) * u)
    }
}
