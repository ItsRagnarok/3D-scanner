import Foundation

/// The distance at which one kind of subject scans best, in metres.
public struct Reach: Sendable, Equatable {
    public var nearest, from, to, farthest: Float
    public init(_ nearest: Float, _ from: Float, _ to: Float, _ farthest: Float) {
        self.nearest = nearest; self.from = from; self.to = to; self.farthest = farthest
    }
}

/// Tells whether the phone is at the right distance, without nervous flicker at the borders.
public struct DistanceGuide: Sendable {
    public enum Zone: Sendable, Equatable { case near, perfect, far }

    public struct Reading: Sendable, Equatable {
        public var zone: Zone
        /// Smoothed distance.
        public var distance: Float
        /// How far to move to get back into the perfect zone.
        public var move: Float
        /// 0 at the border of the perfect zone, 1 at the end of what is usable.
        public var strength: Float
        /// Place on a scale from the nearest to the farthest usable distance.
        public var place: Float
    }

    public let reach: Reach
    public private(set) var reading: Reading?
    private var smooth: Float?

    public init(_ reach: Reach) { self.reach = reach }

    /// - Parameter dt: seconds since the last update.
    public mutating func update(_ distance: Float?, dt: Float) -> Reading? {
        guard let distance else { smooth = nil; reading = nil; return nil }
        let k = 1 - exp(-max(0, dt) / 0.12), d = smooth.map { $0 + (distance - $0) * k } ?? distance
        smooth = d
        // It takes a clear step out to lose the perfect zone, and a clear step in to win it back.
        let slack = (reach.to - reach.from) * 0.08, held = reading?.zone
        let zone: Zone
        switch held {
        case .perfect?: zone = d < reach.from - slack ? .near : d > reach.to + slack ? .far : .perfect
        case .near?: zone = d > reach.to ? .far : d > reach.from + slack ? .perfect : .near
        case .far?: zone = d < reach.from ? .near : d < reach.to - slack ? .perfect : .far
        case nil: zone = d < reach.from ? .near : d > reach.to ? .far : .perfect
        }
        let move = zone == .near ? max(0, reach.from - d) : zone == .far ? max(0, d - reach.to) : 0
        let span = zone == .near ? reach.from - reach.nearest : reach.farthest - reach.to
        let r = Reading(zone: zone, distance: d, move: move, strength: zone == .perfect ? 0 : min(1, move / max(span, 1e-3)),
                        place: max(0, min(1, (d - reach.nearest) / (reach.farthest - reach.nearest))))
        reading = r
        return r
    }
}

/// When the phone should tap the hand that holds it, like a parking sensor.
public struct Pulse: Sendable {
    public enum Beat: Sendable, Equatable { case near(Float), far(Float), arrived, tooFast }
    private var last = -Double.infinity, zone: DistanceGuide.Zone?, since = 0.0

    public init() {}

    public mutating func next(_ r: DistanceGuide.Reading?, tooFast: Bool, at time: Double) -> Beat? {
        guard let r else { zone = nil; return nil }
        if r.zone != zone {
            let first = zone == nil
            zone = r.zone; since = time
            if r.zone == .perfect { last = time; return first ? nil : .arrived }
        }
        if tooFast { guard time - last > 1.1 else { return nil }; last = time; return .tooFast }
        guard r.zone != .perfect, time - since > 0.6, r.strength > 0.08 else { return nil } // a short or slight slip is not worth a buzz
        let pause = r.zone == .near ? 0.42 - 0.3 * Double(r.strength) : 1.1 - 0.45 * Double(r.strength)
        guard time - last >= pause else { return nil }
        last = time
        return r.zone == .near ? .near(r.strength) : .far(r.strength)
    }
}

extension DepthFrame {
    /// How far the subject is: the nearer half of what lies inside its space, or of the middle of the picture when there is no such space yet.
    public func subjectDistance(in region: Region?) -> Float? {
        var d: [Float] = []
        let step = max(1, width / 64)
        for v in stride(from: step / 2, to: height, by: step) {
            for u in stride(from: step / 2, to: width, by: step) {
                let z = depth[v * width + u]
                guard z > 0 else { continue }
                if let region { if region.contains(pose.apply(cameraPoint(u, v, z))) { d.append(z) } }
                else if abs(u * 2 - width) < width / 3, abs(v * 2 - height) < height / 3 { d.append(z) }
            }
        }
        guard d.count > 12 else { return centerDistance }
        d.sort()
        return d[d.count / 4]
    }
}

extension DepthFrame {
    /// Whether the subject fits in the picture above and below, or runs off its edge. Nil when it is hardly in the picture at all.
    /// Works however the phone is turned.
    public func fits(_ region: Region) -> (above: Bool, below: Bool)? {
        func inside(_ u: Int, _ v: Int) -> Bool {
            let z = depth[v * width + u]
            guard z > 0 else { return false }
            let p = pose.apply(cameraPoint(u, v, z))
            return region.contains(p) && p.y > region.bottom + 0.06 // the floor around it does not count
        }
        var seen = 0
        let step = max(1, width / 48)
        for v in stride(from: step, to: height, by: step) { for u in stride(from: step, to: width, by: step) where inside(u, v) { seen += 1 } }
        guard seen > 25 else { return nil }
        var above = 0, below = 0
        func edge(_ u: Int, _ v: Int) {
            guard inside(u, v) else { return }
            let out = normalize(pose.rotate(Vec3((Float(u) - cx) / fx, -(Float(v) - cy) / fy, 0))).y
            if out > 0.5 { above += 1 } else if out < -0.5 { below += 1 }
        }
        for u in stride(from: 2, to: width - 2, by: 2) { edge(u, 2); edge(u, height - 3) }
        for v in stride(from: 2, to: height - 2, by: 2) { edge(2, v); edge(width - 3, v) }
        return (above < 3, below < 3)
    }
}
