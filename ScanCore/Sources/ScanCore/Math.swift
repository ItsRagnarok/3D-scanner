import Foundation

public typealias Vec3 = SIMD3<Float>

@inlinable public func dot(_ a: Vec3, _ b: Vec3) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }
@inlinable public func cross(_ a: Vec3, _ b: Vec3) -> Vec3 {
    Vec3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
@inlinable public func length(_ a: Vec3) -> Float { dot(a, a).squareRoot() }
@inlinable public func normalize(_ a: Vec3) -> Vec3 {
    let l = length(a)
    return l > 0 ? a / l : a
}

/// Rigid transform, stored as the three axes and the position.
public struct Pose: Sendable, Codable {
    public var x, y, z, t: Vec3

    public init(x: Vec3 = Vec3(1, 0, 0), y: Vec3 = Vec3(0, 1, 0), z: Vec3 = Vec3(0, 0, 1), t: Vec3 = .zero) {
        self.x = x; self.y = y; self.z = z; self.t = t
    }

    @inlinable public func rotate(_ p: Vec3) -> Vec3 { x * p.x + y * p.y + z * p.z }
    @inlinable public func apply(_ p: Vec3) -> Vec3 { rotate(p) + t }
    @inlinable public func applyInverse(_ p: Vec3) -> Vec3 {
        let q = p - t
        return Vec3(dot(x, q), dot(y, q), dot(z, q))
    }

    public var inverse: Pose {
        let rx = Vec3(x.x, y.x, z.x), ry = Vec3(x.y, y.y, z.y), rz = Vec3(x.z, y.z, z.z)
        return Pose(x: rx, y: ry, z: rz, t: Vec3(-dot(x, t), -dot(y, t), -dot(z, t)))
    }

    public static func * (a: Pose, b: Pose) -> Pose {
        Pose(x: a.rotate(b.x), y: a.rotate(b.y), z: a.rotate(b.z), t: a.apply(b.t))
    }

    /// Rotation vector (axis times angle) followed by a translation.
    public init(rotation w: Vec3, translation: Vec3) {
        let a = length(w)
        guard a > 1e-9 else { self.init(t: translation); return }
        let k = w / a, c = cos(a), s = sin(a)
        func turn(_ v: Vec3) -> Vec3 { v * c + cross(k, v) * s + k * (dot(k, v) * (1 - c)) }
        self.init(x: turn(Vec3(1, 0, 0)), y: turn(Vec3(0, 1, 0)), z: turn(Vec3(0, 0, 1)), t: translation)
    }

    /// The rotation as axis times angle.
    var rotationVector: Vec3 {
        let a = rotationAngle
        let v = Vec3(y.z - z.y, z.x - x.z, x.y - y.x) / 2
        return a < 1e-4 ? v : v * (a / sin(a))
    }

    public var rotationAngle: Float { acos(max(-1, min(1, (x.x + y.y + z.z - 1) / 2))) }

    /// Camera pose looking from `eye` to `target`: x right, y up, z towards the viewer, as in ARKit.
    public static func looking(from eye: Vec3, to target: Vec3) -> Pose {
        let z = normalize(eye - target)
        let up = abs(z.y) > 0.99 ? Vec3(0, 0, -1) : Vec3(0, 1, 0)
        let x = normalize(cross(up, z))
        return Pose(x: x, y: cross(z, x), z: z, t: eye)
    }
}

public struct Bounds: Sendable, Equatable {
    public var min, max: Vec3
    public init(min: Vec3, max: Vec3) { self.min = min; self.max = max }
    public var size: Vec3 { max - min }
    public var center: Vec3 { (min + max) / 2 }
}

/// Runs `body` for 0..<count on all cores.
@inline(__always)
func parallel(_ count: Int, _ body: (Int) -> Void) {
    guard count > 0 else { return }
    withoutActuallyEscaping(body) { f in
        DispatchQueue.concurrentPerform(iterations: count, execute: f)
    }
}
