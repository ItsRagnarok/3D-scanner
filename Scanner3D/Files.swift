import SceneKit
import UIKit
import ScanCore

/// Turns a model into a file in the temporary folder, ready to share.
enum Files {
    struct Failure: LocalizedError { var errorDescription: String? { "Fișierul nu s-a putut scrie. Verifică spațiul liber de pe telefon." } }

    static func make(_ kind: FileKind, _ mesh: Mesh, scan: Scan, triangles: Int, cuts: [Side: Double], painted: Model? = nil, album: Album? = nil) throws -> URL {
        let name = safe(scan.title)
        if [.usdz, .glb, .obj].contains(kind), let painted, painted.isPainted {
            // A lighter mesh needs its picture made anew; the full one has it already.
            let m = triangles < mesh.triangleCount ? album?.paint(mesh.simplified(to: triangles), side: 2048) ?? painted : painted
            if m.isPainted, let jpeg = m.picture {
                if kind == .usdz { return try usdz(m, name: name) }
                let url = try folder().appending(path: name + (kind == .glb ? ".glb" : "-obj.zip"))
                try (kind == .glb ? Export.glb(m.mesh, uv: m.uv, jpeg: jpeg) : Export.objWithPicture(m.mesh, uv: m.uv, jpeg: jpeg, name: name)).write(to: url, options: .atomic)
                return url
            }
        }
        if kind == .usdz { return try usdz(Model(mesh: mesh.simplified(to: min(triangles, 250_000))), name: name) }
        let data: Data
        if kind.isDrawing {
            let views = [Side.top, .front, .side].map { Drawing.Cut(mesh: mesh, side: $0, share: cuts[$0] ?? Drawing.start($0)) }
            data = kind == .pdf ? Drawing.pdf(views, title: scan.title, voxel: scan.voxel)
                : Export.dxf(views.map { (name: $0.plainName, outlines: $0.outlines(scan.voxel), size: $0.size, origin: $0.origin) })
        } else {
            let m = mesh.triangleCount > triangles ? mesh.simplified(to: triangles) : mesh
            switch kind {
            case .stl: data = Export.stl(m)
            case .threeMF: data = Export.threeMF(m)
            case .obj: data = Export.obj(m)
            case .points: data = Export.ply(m, points: true)
            case .ply: data = Export.ply(m, points: false)
            default: data = Export.glb(m)
            }
        }
        let url = try folder().appending(path: name + "." + kind.ext)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// USDZ through SceneKit, with the colours as a texture, because AR Quick Look ignores vertex colours.
    static func usdz(_ model: Model, name: String) throws -> URL {
        let m = model.mesh, n = m.normals(), a = model.isPainted || m.colors.count != m.positions.count ? nil : m.atlas()
        let uv = model.isPainted ? model.uv : a?.uv, picture = model.isPainted ? model.picture.flatMap(UIImage.init(data:)) : a.flatMap { Studio.image($0.rgba, side: $0.side) }
        let s: [SCNGeometrySource] = [.vectors(m.indices.map { m.positions[Int($0)] }, .vertex), .vectors(m.indices.map { n[Int($0)] }, .normal)]
            + (uv.map { uv in [SCNGeometrySource(textureCoordinates: uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })] } ?? [])
        let e = SCNGeometryElement(indices: (0..<UInt32(m.indices.count)).map { $0 }, primitiveType: .triangles), g = SCNGeometry(sources: s, elements: [e]), mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.roughness.contents = NSNumber(value: 0.9); mat.metalness.contents = NSNumber(value: 0)
        mat.isDoubleSided = true
        if let picture { mat.diffuse.contents = picture; mat.diffuse.mipFilter = .linear } else { mat.diffuse.contents = UIColor(white: 0.8, alpha: 1) }
        g.materials = [mat]
        let scene = SCNScene(), node = SCNNode(geometry: g)
        node.name = "Scan"
        scene.rootNode.addChildNode(node)
        let url = try folder().appending(path: name + ".usdz")
        guard scene.write(to: url, options: nil, delegate: nil, progressHandler: nil) else { throw Failure() }
        return url
    }

    private static func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appending(path: "Export")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Plain letters only: some slicers choke on diacritics.
    static func safe(_ s: String) -> String {
        let t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "ro_RO")).map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let n = String(t).split(separator: "-").joined(separator: "-")
        return n.isEmpty ? "scan" : n
    }

    static func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
}

/// Section drawings, shared by the screen, the DXF and the PDF.
enum Drawing {
    static func start(_ s: Side) -> Double { s == .top ? 0.45 : 0.5 }

    struct Cut {
        let mesh: Mesh, side: Side
        /// Place of the cut in metres along the viewing axis, and where the model starts on that axis.
        let level, low: Float
        let size, origin: SIMD2<Float>

        init(mesh: Mesh, side: Side, share: Double) {
            self.mesh = mesh; self.side = side
            let b = mesh.bounds, i = side == .top ? 1 : side == .front ? 2 : 0
            low = b.min[i]
            level = b.min[i] + b.size[i] * Float(share)
            let p = side.project(b.min).0, q = side.project(b.max).0
            origin = SIMD2(min(p.x, q.x), min(p.y, q.y))
            size = SIMD2(abs(p.x - q.x), abs(p.y - q.y))
        }

        func outlines(_ voxel: Float) -> [Outline] {
            mesh.section(side, at: level).map { $0.simplified(voxel * 0.35) }.filter { $0.length > voxel * 6 }
        }
        var name: String { side == .top ? "Plan" : side == .front ? "Secțiune față" : "Secțiune laterală" }
        var plainName: String { side == .top ? "PLAN" : side == .front ? "SECTIUNE FATA" : "SECTIUNE LATERALA" }
    }

    /// One A4 page for each view, at a standard scale.
    static func pdf(_ cuts: [Cut], title: String, voxel: Float) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595.28, height: 841.89), points = 72 / 0.0254, frame = page.insetBy(dx: 70, dy: 110)
        return UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            for c in cuts {
                ctx.beginPage()
                let need = max(Double(c.size.x) * points / frame.width, Double(c.size.y) * points / frame.height)
                let n = [0.5, 1, 2, 5, 10, 20, 25, 50, 75, 100, 200, 250, 500, 1000].first { $0 >= need } ?? need.rounded(.up)
                let k = points / n, w = Double(c.size.x) * k, h = Double(c.size.y) * k, x = page.midX - w / 2, y = page.midY - h / 2, g = ctx.cgContext
                g.setLineWidth(0.8); g.setLineJoin(.round)
                for o in c.outlines(voxel) {
                    g.addLines(between: o.points.map { CGPoint(x: x + Double($0.x - c.origin.x) * k, y: y + h - Double($0.y - c.origin.y) * k) })
                    if o.closed { g.closePath() }
                    g.strokePath()
                }
                g.setLineWidth(0.4)
                for (a, b) in [((x, y + h + 22), (x + w, y + h + 22)), ((x, y + h + 6), (x, y + h + 27)), ((x + w, y + h + 6), (x + w, y + h + 27)), ((x - 22, y), (x - 22, y + h)), ((x - 27, y), (x - 6, y)), ((x - 27, y + h), (x - 6, y + h))] {
                    g.move(to: CGPoint(x: a.0, y: a.1)); g.addLine(to: CGPoint(x: b.0, y: b.1)); g.strokePath()
                }
                text(Format.length(c.size.x), CGPoint(x: x + w / 2, y: y + h + 32), 9, center: true)
                g.saveGState(); g.translateBy(x: x - 32, y: y + h / 2); g.rotate(by: -.pi / 2); text(Format.length(c.size.y), .zero, 9, center: true); g.restoreGState()
                text(title, CGPoint(x: 40, y: 36), 16, bold: true)
                text("\(c.name), scara \(Format.scale(Float(1 / n)))", CGPoint(x: 40, y: 58), 11)
                text("Tipărește la 100%, fără încadrare în pagină.", CGPoint(x: 40, y: page.height - 48), 9)
            }
        }
    }

    private static func text(_ s: String, _ p: CGPoint, _ size: CGFloat, bold: Bool = false, center: Bool = false) {
        let t = NSAttributedString(string: s, attributes: [.font: UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)]), w = t.size()
        t.draw(at: center ? CGPoint(x: p.x - w.width / 2, y: p.y - w.height / 2) : p)
    }
}
