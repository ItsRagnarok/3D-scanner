import Foundation

/// Marching cubes cases, derived instead of typed in: corner i sits at (i & 1, i >> 1 & 1, i >> 2 & 1).
/// On each face, every run of inside corners gets its own cut, so neighbouring cells always agree and the mesh has no cracks.
enum Cubes {
    /// Edge e joins corner `ends[e].0` to the corner one step along `axis[e]`.
    static let ends: [(Int, Int)] = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)]
    static let axis = [0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2]
    static let triangles: [[UInt8]] = (0..<256).map(build)

    private static let faces = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]] // counter-clockwise from outside

    private static func edge(_ a: Int, _ b: Int) -> Int { ends.firstIndex { $0 == (min(a, b), max(a, b)) }! }

    private static func build(_ mask: Int) -> [UInt8] {
        var next = [Int](repeating: -1, count: 12)
        for f in faces {
            for i in 0..<4 {
                // The run of inside corners starts where the previous corner is outside.
                guard mask >> f[i] & 1 == 1, mask >> f[(i + 3) % 4] & 1 == 0 else { continue }
                var j = i
                while mask >> f[(j + 1) % 4] & 1 == 1 { j += 1 }
                next[edge(f[j % 4], f[(j + 1) % 4])] = edge(f[(i + 3) % 4], f[i])
            }
        }
        var out: [UInt8] = [], seen = [Bool](repeating: false, count: 12)
        for s in 0..<12 where next[s] >= 0 && !seen[s] {
            var loop = [s]
            seen[s] = true
            var e = next[s]
            while e != s { loop.append(e); seen[e] = true; e = next[e] }
            for k in 1..<(loop.count - 1) { out += [UInt8(loop[0]), UInt8(loop[k + 1]), UInt8(loop[k])] }
        }
        return out
    }
}

extension Volume {
    /// The whole surface as one mesh with shared vertices.
    public func surface(minWeight: Float = 1) -> Mesh { mesh(of: Array(0..<blocks.count), minWeight: minWeight) }

    /// The part of the surface inside one super-block, for the live view.
    public func surface(chunk: BlockKey, minWeight: Float = 1) -> Mesh {
        var list: [Int] = []
        for z in 0..<Int32(4) { for y in 0..<Int32(4) { for x in 0..<Int32(4) {
            let b = find(BlockKey(chunk.x << 2 + x, chunk.y << 2 + y, chunk.z << 2 + z))
            if b >= 0 { list.append(Int(b)) }
        } } }
        return mesh(of: list, minWeight: minWeight)
    }

    private func mesh(of list: [Int], minWeight: Float) -> Mesh {
        var out = Mesh()
        // Vertex numbers for the three edges that leave each voxel, block by block.
        var slots: [Int32: Int] = [:], ids: [Int32] = []
        func slot(_ block: Int32) -> Int {
            if let s = slots[block] { return s }
            let s = ids.count
            ids.append(contentsOf: repeatElement(-1, count: Self.cells * 3))
            slots[block] = s
            return s
        }
        let cases = Cubes.triangles
        for b in list {
            let k = keys[b]
            var near = [Int32](repeating: -1, count: 8), nearSlot = [Int](repeating: -1, count: 8)
            for i in 0..<8 { near[i] = i == 0 ? Int32(b) : find(BlockKey(k.x + Int32(i & 1), k.y + Int32(i >> 1 & 1), k.z + Int32(i >> 2 & 1))) }
            for z in 0..<8 { for y in 0..<8 { for x in 0..<8 {
                var mask = 0, ok = true
                var at = (UnsafeMutablePointer<Voxel>?.none, UnsafeMutablePointer<Voxel>?.none, UnsafeMutablePointer<Voxel>?.none, UnsafeMutablePointer<Voxel>?.none,
                          UnsafeMutablePointer<Voxel>?.none, UnsafeMutablePointer<Voxel>?.none, UnsafeMutablePointer<Voxel>?.none, UnsafeMutablePointer<Voxel>?.none)
                withUnsafeMutableBytes(of: &at) { raw in
                    let at = raw.bindMemory(to: UnsafeMutablePointer<Voxel>?.self)
                    for c in 0..<8 {
                        let cx = x + (c & 1), cy = y + (c >> 1 & 1), cz = z + (c >> 2 & 1)
                        let n = near[(cx >> 3) | (cy >> 3) << 1 | (cz >> 3) << 2]
                        guard n >= 0 else { ok = false; return }
                        let v = blocks[Int(n)] + ((cz & 7) * 64 + (cy & 7) * 8 + (cx & 7))
                        guard v.pointee.weight >= minWeight else { ok = false; return }
                        if v.pointee.sdf < 0 { mask |= 1 << c }
                        at[c] = v
                    }
                }
                guard ok, mask != 0, mask != 255 else { continue }
                withUnsafeMutableBytes(of: &at) { raw in
                    let at = raw.bindMemory(to: UnsafeMutablePointer<Voxel>?.self)
                    var vertex = (Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1))
                    withUnsafeMutableBytes(of: &vertex) { raw in
                        let vertex = raw.bindMemory(to: Int32.self)
                        for e in cases[mask] {
                            let e = Int(e)
                            if vertex[e] < 0 {
                                let (a, c) = Cubes.ends[e]
                                let cx = x + (a & 1), cy = y + (a >> 1 & 1), cz = z + (a >> 2 & 1), q = (cx >> 3) | (cy >> 3) << 1 | (cz >> 3) << 2
                                if nearSlot[q] < 0 { nearSlot[q] = slot(near[q]) }
                                let id = nearSlot[q] + ((cz & 7) * 64 + (cy & 7) * 8 + (cx & 7)) * 3 + Cubes.axis[e]
                                if ids[id] < 0 {
                                    let va = at[a]!.pointee, vb = at[c]!.pointee
                                    let t = max(0.001, min(0.999, va.sdf / (va.sdf - vb.sdf)))
                                    var p = Vec3(Float(Int(k.x) * 8 + cx), Float(Int(k.y) * 8 + cy), Float(Int(k.z) * 8 + cz)) + 0.5
                                    p[Cubes.axis[e]] += t
                                    ids[id] = Int32(out.positions.count)
                                    out.positions.append(p * voxel)
                                    let from = va.colorWeight == 0 ? vb : va, to = vb.colorWeight == 0 ? va : vb
                                    func mix(_ i: UInt8, _ j: UInt8) -> UInt8 { UInt8(max(0, min(255, Float(i) + (Float(j) - Float(i)) * t))) }
                                    out.colors.append(from.colorWeight == 0 ? SIMD3(200, 200, 200) : SIMD3(mix(from.r, to.r), mix(from.g, to.g), mix(from.b, to.b)))
                                }
                                vertex[e] = ids[id]
                            }
                            out.indices.append(UInt32(vertex[e]))
                        }
                    }
                }
            } } }
        }
        return out
    }
}
