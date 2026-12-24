import SceneKit
import ScanCore

// ScanCore and simd both offer these; the app settles on one.
func length(_ v: Vec3) -> Float { simd_length(v) }
func normalize(_ v: Vec3) -> Vec3 { simd_length(v) > 0 ? simd_normalize(v) : v }

extension SCNGeometrySource {
    static func vectors(_ v: [Vec3], _ semantic: Semantic) -> SCNGeometrySource {
        SCNGeometrySource(data: v.withUnsafeBytes { Data($0) }, semantic: semantic, vectorCount: v.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<Vec3>.stride)
    }
}

extension SCNGeometry {
    static func surface(_ m: Mesh, colors: Bool = true) -> SCNGeometry {
        var s: [SCNGeometrySource] = [.vectors(m.positions, .vertex), .vectors(m.normals(), .normal)]
        if colors, m.colors.count == m.positions.count { s.append(.vectors(m.colors.map(linear), .color)) }
        let e = SCNGeometryElement(data: m.indices.withUnsafeBytes { Data($0) }, primitiveType: .triangles, primitiveCount: m.triangleCount, bytesPerIndex: 4)
        return SCNGeometry(sources: s, elements: [e])
    }

    /// The model with its picture. Corners are not shared, because each triangle has its own place in the picture.
    static func painted(_ m: Model) -> SCNGeometry? {
        guard m.isPainted, let jpeg = m.picture, let image = UIImage(data: jpeg) else { return nil }
        let mesh = m.mesh, n = mesh.normals()
        let uv = SCNGeometrySource(data: m.uv.withUnsafeBytes { Data($0) }, semantic: .texcoord, vectorCount: m.uv.count, usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8)
        let e = SCNGeometryElement(data: (0..<UInt32(mesh.indices.count)).map { $0 }.withUnsafeBytes { Data($0) }, primitiveType: .triangles, primitiveCount: mesh.triangleCount, bytesPerIndex: 4)
        let g = SCNGeometry(sources: [.vectors(mesh.indices.map { mesh.positions[Int($0)] }, .vertex), .vectors(mesh.indices.map { n[Int($0)] }, .normal), uv], elements: [e]), mat = SCNMaterial()
        // The light is already in the picture; a little shading from the viewer's side keeps the shape readable.
        mat.lightingModel = .constant
        mat.shaderModifiers = [.fragment: "_output.color.rgb *= 0.78 + 0.3 * clamp(dot(normalize(_surface.normal), normalize(float3(0.25, 0.55, 0.8))), 0.0, 1.0);"]
        mat.diffuse.contents = image
        mat.diffuse.mipFilter = .linear; mat.diffuse.maxAnisotropy = 8
        mat.diffuse.wrapS = .clamp; mat.diffuse.wrapT = .clamp
        g.materials = [mat]
        return g
    }

    static func points(_ p: [Vec3], colors: [Vec3], size: CGFloat) -> SCNGeometry {
        let e = SCNGeometryElement(data: (0..<UInt32(p.count)).map { $0 }.withUnsafeBytes { Data($0) }, primitiveType: .point, primitiveCount: p.count, bytesPerIndex: 4)
        e.pointSize = 0.01; e.minimumPointScreenSpaceRadius = size / 2; e.maximumPointScreenSpaceRadius = size / 2
        let g = SCNGeometry(sources: [.vectors(p, .vertex), .vectors(colors, .color)], elements: [e])
        g.materials = [.flat(.white)]
        return g
    }

    static func lines(_ pairs: [Vec3], _ color: UIColor) -> SCNGeometry {
        let e = SCNGeometryElement(data: (0..<UInt32(pairs.count)).map { $0 }.withUnsafeBytes { Data($0) }, primitiveType: .line, primitiveCount: pairs.count / 2, bytesPerIndex: 4)
        let g = SCNGeometry(sources: [.vectors(pairs, .vertex)], elements: [e])
        g.materials = [.flat(color)]
        return g
    }
}

/// SceneKit takes vertex colours as linear light.
private let lightness: [Float] = (0..<256).map { let c = Float($0) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
func linear(_ c: SIMD3<UInt8>) -> Vec3 { Vec3(lightness[Int(c.x)], lightness[Int(c.y)], lightness[Int(c.z)]) }

extension SCNMaterial {
    static func flat(_ c: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = c
        return m
    }
}

extension UIColor {
    func scaled(_ k: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: r * k, green: g * k, blue: b * k, alpha: a)
    }
}
