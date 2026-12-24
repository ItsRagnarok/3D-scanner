import Foundation

extension Mesh {
    /// Takes the floor (or the table) away from around the subject, and the crumbs that floated beside it.
    /// - Parameter band: how far above the floor a level patch still counts as floor.
    public func withoutFloor(at floor: Float, band: Float) -> Mesh {
        var out = self
        out.indices.removeAll(keepingCapacity: true)
        for t in 0..<triangleCount {
            let (a, b, c) = triangle(t), pa = positions[a], pb = positions[b], pc = positions[c], top = max(pa.y, pb.y, pc.y)
            if top < floor + band * 0.35 { continue }
            if top < floor + band, normalize(cross(pb - pa, pc - pa)).y > 0.75 { continue }
            out.indices += [UInt32(a), UInt32(b), UInt32(c)]
        }
        out.compact()
        return out
    }

    /// Openings that end just above the floor are extended straight down to it and get a flat lid, so the model stands.
    @discardableResult
    public mutating func seat(on floor: Float, reach: Float) -> Int {
        var done = 0
        let colored = colors.count == positions.count
        for loop in openings() {
            guard loop.count > 7, loop.allSatisfy({ positions[Int($0)].y < floor + reach }) else { continue }
            let back = Array(loop.reversed()), n = back.count, base = UInt32(positions.count)
            for v in back { var p = positions[Int(v)]; p.y = floor; positions.append(p); if colored { colors.append(colors[Int(v)]) } }
            for i in 0..<n { let j = (i + 1) % n; indices += [back[i], back[j], base + UInt32(j), back[i], base + UInt32(j), base + UInt32(i)] }
            let rim = (0..<n).map { base + UInt32($0) }
            guard let lid = Self.earClip(rim.map { positions[Int($0)] }, normal: Vec3(0, -1, 0)) else { continue }
            indices += lid.map { rim[$0] }
            done += 1
        }
        return done
    }

    /// Removes details narrower than the scan can really tell: pin-prick openings and tiny loops at the rim.
    public mutating func mend(widest: Float) { closeOpenings(widest: widest) }

    /// Turns the scan into something a slicer accepts: closed on all sides, standing on the bed.
    /// - Parameter wall: for rooms and single facades, the thickness to give the surface. Nil makes a solid body.
    public func printable(floor: Float?, reach: Float, wall: Float?) -> Mesh {
        var m = self
        m.compact()
        if let wall { m = m.shell(thickness: wall) }
        else {
            if let floor { m.seat(on: floor, reach: reach) }
            m.closeOpenings()
        }
        return m
    }
}
