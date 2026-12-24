import Foundation

struct Bytes {
    var data = Data()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func f32(_ v: Float) { u32(v.bitPattern) }
    mutating func vec(_ v: Vec3) { f32(v.x); f32(v.y); f32(v.z) }
    mutating func text(_ s: String) { data.append(contentsOf: s.utf8) }
}

/// Printers and CAD have z up; the scan has y up.
@inline(__always) private func zUp(_ p: Vec3) -> Vec3 { Vec3(p.x, -p.z, p.y) }

/// Short decimal text without locale or exponent, faster than String(format:).
func number(_ v: Float, _ places: Int = 4) -> String {
    guard v.isFinite else { return "0" }
    var unit = 1
    for _ in 0..<places { unit *= 10 }
    let n = Int((Double(v) * Double(unit)).rounded()), a = abs(n), whole = a / unit
    var frac = String(a % unit)
    if a % unit == 0 { return (n < 0 ? "-" : "") + String(whole) }
    frac = String(repeating: "0", count: places - frac.count) + frac
    while frac.last == "0" { frac.removeLast() }
    return (n < 0 ? "-" : "") + String(whole) + "." + frac
}

public enum Export {
    /// Binary STL in millimetres, z up.
    public static func stl(_ m: Mesh) -> Data {
        var out = Bytes()
        out.data.reserveCapacity(84 + m.triangleCount * 50)
        var head = Array("3D Scanner, unit: mm".utf8)
        head += Array(repeating: 0, count: 80 - head.count)
        out.data.append(contentsOf: head)
        out.u32(UInt32(m.triangleCount))
        for t in 0..<m.triangleCount {
            let (a, b, c) = m.triangle(t), p = zUp(m.positions[a]) * 1000, q = zUp(m.positions[b]) * 1000, r = zUp(m.positions[c]) * 1000
            out.vec(normalize(cross(q - p, r - p))); out.vec(p); out.vec(q); out.vec(r); out.u16(0)
        }
        return out.data
    }

    /// 3MF in millimetres, z up, with a colour for each corner.
    public static func threeMF(_ m: Mesh) -> Data {
        let colored = m.colors.count == m.positions.count && !m.colors.isEmpty
        var x = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<model unit=\"millimeter\" xml:lang=\"en-US\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\" xmlns:m=\"http://schemas.microsoft.com/3dmanufacturing/material/2015/02\">\n<resources>\n"
        var palette: [SIMD3<UInt8>: Int] = [:], pick: [Int] = []
        if colored {
            // 4 bits a channel keeps the palette small.
            var list: [SIMD3<UInt8>] = []
            pick = m.colors.map { c in
                let q = SIMD3<UInt8>(c.x / 17 * 17, c.y / 17 * 17, c.z / 17 * 17)
                if let i = palette[q] { return i }
                palette[q] = list.count; list.append(q)
                return list.count - 1
            }
            x += "<m:colorgroup id=\"2\">\n"
            for c in list { x += "<m:color color=\"#" + hex(c.x) + hex(c.y) + hex(c.z) + "\"/>\n" }
            x += "</m:colorgroup>\n"
        }
        x += "<object id=\"1\" type=\"model\"" + (colored ? " pid=\"2\" pindex=\"0\"" : "") + ">\n<mesh>\n<vertices>\n"
        for p in m.positions { let q = zUp(p) * 1000; x += "<vertex x=\"" + number(q.x) + "\" y=\"" + number(q.y) + "\" z=\"" + number(q.z) + "\"/>\n" }
        x += "</vertices>\n<triangles>\n"
        for t in 0..<m.triangleCount {
            let (a, b, c) = m.triangle(t)
            x += "<triangle v1=\"\(a)\" v2=\"\(b)\" v3=\"\(c)\"" + (colored ? " pid=\"2\" p1=\"\(pick[a])\" p2=\"\(pick[b])\" p3=\"\(pick[c])\"" : "") + "/>\n"
        }
        x += "</triangles>\n</mesh>\n</object>\n</resources>\n<build>\n<item objectid=\"1\"/>\n</build>\n</model>\n"
        let types = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"model\" ContentType=\"application/vnd.ms-package.3dmanufacturing-3dmodel+xml\"/></Types>"
        let rels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Target=\"/3D/3dmodel.model\" Id=\"rel0\" Type=\"http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel\"/></Relationships>"
        return Zip.store([("[Content_Types].xml", Data(types.utf8)), ("_rels/.rels", Data(rels.utf8)), ("3D/3dmodel.model", Data(x.utf8))])
    }

    private static func hex(_ v: UInt8) -> String { let s = String(v, radix: 16, uppercase: true); return s.count == 1 ? "0" + s : s }

    /// OBJ in metres, y up, with vertex colours after the position (read by MeshLab, Blender, Rhino).
    public static func obj(_ m: Mesh) -> Data {
        var s = "# 3D Scanner, unit: m\no Scan\n"
        let colored = m.colors.count == m.positions.count
        for (i, p) in m.positions.enumerated() {
            s += "v " + number(p.x, 5) + " " + number(p.y, 5) + " " + number(p.z, 5)
            if colored { let c = SIMD3<Float>(m.colors[i]) / 255; s += " " + number(c.x, 3) + " " + number(c.y, 3) + " " + number(c.z, 3) }
            s += "\n"
        }
        for n in m.normals() { s += "vn " + number(n.x, 3) + " " + number(n.y, 3) + " " + number(n.z, 3) + "\n" }
        for t in 0..<m.triangleCount { let (a, b, c) = m.triangle(t); s += "f \(a + 1)//\(a + 1) \(b + 1)//\(b + 1) \(c + 1)//\(c + 1)\n" }
        return Data(s.utf8)
    }

    /// Binary PLY in metres with colours; `points` leaves the triangles out.
    public static func ply(_ m: Mesh, points: Bool) -> Data {
        var out = Bytes()
        let colored = m.colors.count == m.positions.count
        out.text("ply\nformat binary_little_endian 1.0\ncomment 3D Scanner, unit: m\nelement vertex \(m.positions.count)\nproperty float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\nproperty uchar red\nproperty uchar green\nproperty uchar blue\n")
        if !points { out.text("element face \(m.triangleCount)\nproperty list uchar int vertex_indices\n") }
        out.text("end_header\n")
        let n = m.normals()
        for (i, p) in m.positions.enumerated() {
            out.vec(p); out.vec(n[i])
            let c = colored ? m.colors[i] : SIMD3(200, 200, 200)
            out.u8(c.x); out.u8(c.y); out.u8(c.z)
        }
        if !points { for t in 0..<m.triangleCount { out.u8(3); out.u32(m.indices[t * 3]); out.u32(m.indices[t * 3 + 1]); out.u32(m.indices[t * 3 + 2]) } }
        return out.data
    }

    /// glTF binary with vertex colours, in metres.
    public static func glb(_ m: Mesh) -> Data {
        var bin = Bytes()
        for p in m.positions { bin.vec(p) }
        for n in m.normals() { bin.vec(n) }
        let colored = m.colors.count == m.positions.count
        for i in 0..<m.positions.count {
            // glTF wants linear colours, the camera gives sRGB.
            let c = colored ? SIMD3<Float>(m.colors[i]) / 255 : Vec3(repeating: 0.8)
            for k in 0..<3 { bin.u16(UInt16(pow(c[k], 2.2) * 65535)) }
            bin.u16(65535)
        }
        for i in m.indices { bin.u32(i) }
        let v = m.positions.count, b = m.bounds, total = bin.data.count
        func arr(_ p: Vec3) -> String { "[\(p.x),\(p.y),\(p.z)]" }
        var json = "{\"asset\":{\"version\":\"2.0\",\"generator\":\"3D Scanner\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}],\"nodes\":[{\"mesh\":0,\"name\":\"Scan\"}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0,\"NORMAL\":1,\"COLOR_0\":2},\"indices\":3,\"material\":0}]}],\"materials\":[{\"pbrMetallicRoughness\":{\"metallicFactor\":0,\"roughnessFactor\":0.9},\"doubleSided\":true}],"
        json += "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":\(v),\"type\":\"VEC3\",\"min\":\(arr(b.min)),\"max\":\(arr(b.max))},{\"bufferView\":1,\"componentType\":5126,\"count\":\(v),\"type\":\"VEC3\"},{\"bufferView\":2,\"componentType\":5123,\"normalized\":true,\"count\":\(v),\"type\":\"VEC4\"},{\"bufferView\":3,\"componentType\":5125,\"count\":\(m.indices.count),\"type\":\"SCALAR\"}],"
        json += "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":\(v * 12),\"target\":34962},{\"buffer\":0,\"byteOffset\":\(v * 12),\"byteLength\":\(v * 12),\"target\":34962},{\"buffer\":0,\"byteOffset\":\(v * 24),\"byteLength\":\(v * 8),\"target\":34962},{\"buffer\":0,\"byteOffset\":\(v * 32),\"byteLength\":\(m.indices.count * 4),\"target\":34963}],\"buffers\":[{\"byteLength\":\(total)}]}"
        while json.utf8.count % 4 != 0 { json += " " }
        var out = Bytes()
        out.text("glTF"); out.u32(2); out.u32(UInt32(28 + json.utf8.count + total))
        out.u32(UInt32(json.utf8.count)); out.text("JSON"); out.text(json)
        out.u32(UInt32(total)); out.text("BIN\0"); out.data.append(bin.data)
        return out.data
    }

    /// glTF binary with the picture inside; `jpeg` is the skin's image.
    public static func glb(_ m: Mesh, uv: [SIMD2<Float>], jpeg: Data) -> Data {
        var bin = Bytes()
        let n = m.normals(), count = m.indices.count
        for i in m.indices { bin.vec(m.positions[Int(i)]) }
        for i in m.indices { bin.vec(n[Int(i)]) }
        for t in uv { bin.f32(t.x); bin.f32(t.y) }
        let image = bin.data.count
        bin.data.append(jpeg)
        while bin.data.count % 4 != 0 { bin.u8(0) }
        let b = m.bounds, total = bin.data.count
        func arr(_ p: Vec3) -> String { "[\(p.x),\(p.y),\(p.z)]" }
        var json = "{\"asset\":{\"version\":\"2.0\",\"generator\":\"3D Scanner\"},\"extensionsUsed\":[\"KHR_materials_unlit\"],\"scene\":0,\"scenes\":[{\"nodes\":[0]}],\"nodes\":[{\"mesh\":0,\"name\":\"Scan\"}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0,\"NORMAL\":1,\"TEXCOORD_0\":2},\"material\":0}]}],\"materials\":[{\"pbrMetallicRoughness\":{\"baseColorTexture\":{\"index\":0},\"metallicFactor\":0,\"roughnessFactor\":0.9},\"doubleSided\":true,\"extensions\":{\"KHR_materials_unlit\":{}}}],\"textures\":[{\"source\":0,\"sampler\":0}],\"samplers\":[{\"magFilter\":9729,\"minFilter\":9729,\"wrapS\":33071,\"wrapT\":33071}],\"images\":[{\"bufferView\":3,\"mimeType\":\"image/jpeg\"}],"
        json += "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":\(count),\"type\":\"VEC3\",\"min\":\(arr(b.min)),\"max\":\(arr(b.max))},{\"bufferView\":1,\"componentType\":5126,\"count\":\(count),\"type\":\"VEC3\"},{\"bufferView\":2,\"componentType\":5126,\"count\":\(count),\"type\":\"VEC2\"}],"
        json += "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":\(count * 12),\"target\":34962},{\"buffer\":0,\"byteOffset\":\(count * 12),\"byteLength\":\(count * 12),\"target\":34962},{\"buffer\":0,\"byteOffset\":\(count * 24),\"byteLength\":\(count * 8),\"target\":34962},{\"buffer\":0,\"byteOffset\":\(image),\"byteLength\":\(jpeg.count)}],\"buffers\":[{\"byteLength\":\(total)}]}"
        while json.utf8.count % 4 != 0 { json += " " }
        var out = Bytes()
        out.text("glTF"); out.u32(2); out.u32(UInt32(28 + json.utf8.count + total))
        out.u32(UInt32(json.utf8.count)); out.text("JSON"); out.text(json)
        out.u32(UInt32(total)); out.text("BIN\0"); out.data.append(bin.data)
        return out.data
    }

    /// Zip with the OBJ, its material and its picture.
    public static func objWithPicture(_ m: Mesh, uv: [SIMD2<Float>], jpeg: Data, name: String) -> Data {
        var s = "# 3D Scanner, unit: m\nmtllib \(name).mtl\no Scan\nusemtl scan\n"
        for p in m.positions { s += "v " + number(p.x, 5) + " " + number(p.y, 5) + " " + number(p.z, 5) + "\n" }
        for t in uv { s += "vt " + number(t.x, 6) + " " + number(1 - t.y, 6) + "\n" }
        for n in m.normals() { s += "vn " + number(n.x, 3) + " " + number(n.y, 3) + " " + number(n.z, 3) + "\n" }
        for t in 0..<m.triangleCount { let (a, b, c) = m.triangle(t), k = t * 3; s += "f \(a + 1)/\(k + 1)/\(a + 1) \(b + 1)/\(k + 2)/\(b + 1) \(c + 1)/\(k + 3)/\(c + 1)\n" }
        let mtl = "newmtl scan\nKa 1 1 1\nKd 1 1 1\nKs 0 0 0\nillum 1\nmap_Kd \(name).jpg\n"
        return Zip.store([(name + ".obj", Data(s.utf8)), (name + ".mtl", Data(mtl.utf8)), (name + ".jpg", jpeg)])
    }

    /// Any files in one zip, uncompressed.
    public static func bundle(_ files: [(String, Data)]) -> Data { Zip.store(files) }

    /// DXF drawing (R12, opens everywhere) in millimetres: section lines, and overall dimensions as lines with text.
    public static func dxf(_ views: [(name: String, outlines: [Outline], size: SIMD2<Float>, origin: SIMD2<Float>)]) -> Data {
        var s = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n0\nENDSEC\n0\nSECTION\n2\nTABLES\n0\nTABLE\n2\nLAYER\n70\n2\n0\nLAYER\n2\nSECTIUNE\n70\n0\n62\n7\n6\nCONTINUOUS\n0\nLAYER\n2\nCOTE\n70\n0\n62\n5\n6\nCONTINUOUS\n0\nENDTAB\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n"
        func f(_ v: Float) -> String { number(v * 1000, 2) }
        func line(_ a: SIMD2<Float>, _ b: SIMD2<Float>) { s += "0\nLINE\n8\nCOTE\n10\n\(f(a.x))\n20\n\(f(a.y))\n11\n\(f(b.x))\n21\n\(f(b.y))\n" }
        func text(_ p: SIMD2<Float>, _ t: String, _ h: Float, _ angle: Int = 0) { s += "0\nTEXT\n8\nCOTE\n10\n\(f(p.x))\n20\n\(f(p.y))\n40\n\(f(h))\n1\n\(t)\n50\n\(angle)\n" }
        var shift: Float = 0
        for v in views {
            let o = SIMD2(shift, 0) - v.origin, unit = max(v.size.x, v.size.y) * 0.03
            for l in v.outlines where l.points.count > 1 {
                s += "0\nPOLYLINE\n8\nSECTIUNE\n66\n1\n70\n\(l.closed ? 1 : 0)\n"
                for p in l.points { s += "0\nVERTEX\n8\nSECTIUNE\n10\n\(f(p.x + o.x))\n20\n\(f(p.y + o.y))\n" }
                s += "0\nSEQEND\n8\nSECTIUNE\n"
            }
            let y = -unit * 2, x = shift - unit * 2
            line(SIMD2(shift, y), SIMD2(shift + v.size.x, y)); line(SIMD2(shift, 0), SIMD2(shift, y * 1.3)); line(SIMD2(shift + v.size.x, 0), SIMD2(shift + v.size.x, y * 1.3))
            line(SIMD2(x, 0), SIMD2(x, v.size.y)); line(SIMD2(shift, 0), SIMD2(shift - unit * 2.6, 0)); line(SIMD2(shift, v.size.y), SIMD2(shift - unit * 2.6, v.size.y))
            text(SIMD2(shift + v.size.x / 2, y - unit * 1.4), f(v.size.x).split(separator: ".")[0] + "", unit)
            text(SIMD2(x - unit * 0.4, v.size.y / 2), f(v.size.y).split(separator: ".")[0] + "", unit, 90)
            text(SIMD2(shift, v.size.y + unit), v.name, unit)
            shift += v.size.x + unit * 10
        }
        s += "0\nENDSEC\n0\nEOF\n"
        return Data(s.utf8)
    }
}

/// Zip archive without compression: all that 3MF needs.
enum Zip {
    static let table: [UInt32] = (0..<256).map { i in (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }

    static func crc(_ d: Data) -> UInt32 {
        var c = UInt32.max
        d.withUnsafeBytes { for b in $0 { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) } }
        return ~c
    }

    static func store(_ files: [(String, Data)]) -> Data {
        var out = Bytes(), list = Bytes()
        for (name, data) in files {
            let at = UInt32(out.data.count), sum = crc(data), n = UInt32(data.count)
            out.u32(0x0403_4B50)
            var common = Bytes()
            common.u16(20); common.u16(0); common.u16(0); common.u16(0); common.u16(0x21); common.u32(sum); common.u32(n); common.u32(n); common.u16(UInt16(name.utf8.count)); common.u16(0)
            out.data.append(common.data); out.text(name); out.data.append(data)
            list.u32(0x0201_4B50); list.u16(20); list.data.append(common.data)
            list.u16(0); list.u16(0); list.u16(0); list.u32(0); list.u32(at); list.text(name)
        }
        let start = UInt32(out.data.count)
        out.data.append(list.data)
        out.u32(0x0605_4B50); out.u16(0); out.u16(0); out.u16(UInt16(files.count)); out.u16(UInt16(files.count)); out.u32(UInt32(list.data.count)); out.u32(start); out.u16(0)
        return out.data
    }
}

extension Mesh {
    /// The app's own file: everything, exactly, and quick to read back.
    public func encoded() -> Data {
        var out = Bytes()
        out.text("S3D1"); out.u32(UInt32(positions.count)); out.u32(UInt32(indices.count)); out.u32(colors.count == positions.count ? 1 : 0)
        for p in positions { out.vec(p) }
        indices.withUnsafeBytes { out.data.append(contentsOf: $0) }
        if colors.count == positions.count { for c in colors { out.u8(c.x); out.u8(c.y); out.u8(c.z) } }
        return out.data
    }

    public init?(encoded d: Data) {
        let ok: Mesh? = d.withUnsafeBytes { raw in
            guard raw.count >= 16, raw[0] == 0x53, raw[1] == 0x33, raw[2] == 0x44, raw[3] == 0x31 else { return nil }
            func u32(_ i: Int) -> UInt32 { raw.loadUnaligned(fromByteOffset: i, as: UInt32.self) }
            let n = Int(u32(4)), k = Int(u32(8)), colored = u32(12) == 1
            guard raw.count == 16 + n * 12 + k * 4 + (colored ? n * 3 : 0), k % 3 == 0 else { return nil }
            func f(_ i: Int) -> Float { raw.loadUnaligned(fromByteOffset: i, as: Float.self) }
            var m = Mesh()
            m.positions = (0..<n).map { Vec3(f(16 + $0 * 12), f(20 + $0 * 12), f(24 + $0 * 12)) }
            let s = 16 + n * 12, c = s + k * 4
            m.indices = (0..<k).map { u32(s + $0 * 4) }
            guard m.indices.allSatisfy({ $0 < n }) else { return nil }
            if colored { m.colors = (0..<n).map { SIMD3(raw[c + $0 * 3], raw[c + $0 * 3 + 1], raw[c + $0 * 3 + 2]) } }
            return m
        }
        guard let ok else { return nil }
        self = ok
    }
}
