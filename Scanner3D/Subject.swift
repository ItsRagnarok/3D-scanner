import SwiftUI
import ScanCore

/// What is being scanned. Each kind has its own look, its own advice and its own settings for the fusion.
enum Subject: String, Codable, CaseIterable, Identifiable {
    case building, model, person, room, object
    var id: String { rawValue }

    var name: String { ["Clădire", "Machetă", "Om", "Încăpere", "Obiect"][index] }
    var what: String {
        ["Case, fațade, monumente", "Machete de arhitectură, modele pe masă", "Corp întreg, bust sau doar fața", "Camere, apartamente, spații de lucru", "Vase, piese, jucării, sculpturi"][index]
    }
    var index: Int { Self.allCases.firstIndex(of: self)! }
    var color: Color {
        [Color(hex: 0x7DB9F5), Color(hex: 0xFFC933), Color(hex: 0xFF8468), Color(hex: 0xB9A3F7), Color(hex: 0xF7A1C4)][index]
    }
    var icon: String { ["building.columns", "building.2.crop.circle", "figure.stand", "sofa", "cube"][index] }
    var range: String { ["2–4 m de perete", "40–80 cm", "0,9–1,7 m, fața la 30 cm", "1,5–3 m de perete", "27–55 cm"][index] }
    var how: String { ["LiDAR", "LiDAR", "LiDAR sau TrueDepth", "LiDAR", "LiDAR"][index] }

    var prepTitle: String {
        ["Mergi în jurul clădirii", "Fă două ture în jurul mesei", "Tu te miști, persoana nu", "Mergi pe lângă pereți", "Ocolește obiectul încet"][index]
    }
    var tips: [String] {
        switch self {
        case .building: ["LiDAR-ul măsoară până la 5 m. Etajele de sus le prinzi de la balcon sau de pe schelă.", "Evită soarele direct, slăbește semnalul."]
        case .model: ["Prima tură de sus, a doua la nivelul machetei.", "Mergi încet, cu lumină bună. Așa ies și detaliile mici.", "Plexiglasul și oglinzile ies prost. Dă-le jos dacă poți."]
        case .person: ["Brațele puțin depărtate de corp, privirea înainte.", "Lumină bună și mers încet, un cerc complet.", "Ridică telefonul la un moment dat, ca să prinzi și creștetul."]
        case .room: ["Pornește din ușă și fă un tur complet.", "Aprinde lumina, telefonul își urmărește mai bine poziția.", "Oglinzile și geamurile mari păcălesc LiDAR-ul."]
        case .object: ["Pune-l pe o masă goală, cu loc în jur.", "Trei ture încete: de jos, din față și de sus.", "Obiectele lucioase, transparente sau mai mici de 10 cm ies greu."]
        }
    }
    static let faceTips = ["Ține telefonul cu ecranul spre față.", "Stânga, dreapta, sus, jos, cu expresie neutră."]

    /// Where the sensor is most exact and the pictures show most, without losing sight of the whole.
    func reach(face: Bool) -> Reach {
        if face { return Reach(0.15, 0.25, 0.4, 0.6) }
        switch self {
        case .building: return Reach(1, 2, 4, 5)
        case .model: return Reach(0.22, 0.4, 0.8, 1.4)
        case .person: return Reach(0.5, 0.9, 1.7, 2.4)
        case .room: return Reach(0.6, 1.5, 3, 4.8)
        case .object: return Reach(0.2, 0.27, 0.55, 0.9)
        }
    }

    /// Scales offered in AR, as 1:n.
    var scales: [Float] {
        switch self {
        case .building: [100, 50, 20]
        case .model: [2, 1, 0.5]
        case .person: [10, 5, 1]
        case .room: [50, 20, 10]
        case .object: [2, 1, 0.5]
        }
    }
    /// First suggestion for the height of a print, in centimetres.
    var printHeight: Double { [15, 12, 18, 6, 15][index] }
    /// Rooms and facades are surfaces, not bodies: they get a wall instead of being filled in.
    var isSurface: Bool { self == .room }
}

/// Settings of the fusion. Lengths in metres.
struct Recipe {
    /// Grid of the live view, and of the final model.
    var voxel, fine: Float
    var range: ClosedRange<Float>
    /// Readings below this confidence (0–2) are dropped.
    var confidence: UInt8
    /// Radius and height of the space around the subject; nil scans everything in sight.
    var reach: (radius: Float, height: Float)?
    /// How far behind the point in the middle of the picture the subject's axis is.
    var depth: Float = 0
    var refines: Bool
    var smoothing: Int
    /// How far the photos may move the surface, and the size of one photo pixel on it.
    var relief, pixel: Float
    /// Triangles of the final model.
    var budget: Int

    init(_ s: Subject, face: Bool) {
        if face {
            self.init(voxel: 0.0025, fine: 0.0015, range: 0.15...0.7, confidence: 0, reach: (0.17, 0.42), refines: true, smoothing: 3, relief: 0.003, pixel: 0.0004, budget: 200_000)
            return
        }
        switch s {
        case .building: self.init(voxel: 0.04, fine: 0.028, range: 0.3...5, confidence: 1, refines: false, smoothing: 2, relief: 0.035, pixel: 0.003, budget: 300_000)
        case .room: self.init(voxel: 0.025, fine: 0.016, range: 0.3...5, confidence: 1, refines: false, smoothing: 2, relief: 0.018, pixel: 0.002, budget: 300_000)
        case .person: self.init(voxel: 0.008, fine: 0.004, range: 0.25...2.6, confidence: 2, reach: (0.65, 2.25), depth: 0.12, refines: true, smoothing: 3, relief: 0.007, pixel: 0.0012, budget: 220_000)
        case .model: self.init(voxel: 0.005, fine: 0.003, range: 0.2...1.6, confidence: 2, reach: (0.75, 0.8), depth: 0.2, refines: true, smoothing: 2, relief: 0.006, pixel: 0.0006, budget: 260_000)
        case .object: self.init(voxel: 0.004, fine: 0.002, range: 0.2...1.0, confidence: 2, reach: (0.3, 0.6), depth: 0.05, refines: true, smoothing: 3, relief: 0.006, pixel: 0.0005, budget: 220_000)
        }
    }

    private init(voxel: Float, fine: Float, range: ClosedRange<Float>, confidence: UInt8, reach: (radius: Float, height: Float)? = nil, depth: Float = 0, refines: Bool, smoothing: Int, relief: Float, pixel: Float, budget: Int) {
        self.voxel = voxel; self.fine = fine; self.range = range; self.confidence = confidence; self.reach = reach; self.depth = depth; self.refines = refines
        self.smoothing = smoothing; self.relief = relief; self.pixel = pixel; self.budget = budget
    }
}

/// What the scan is for. Decides which files are offered.
enum Purpose: String, Codable, CaseIterable, Identifiable {
    case print, cad, ar, art
    var id: String { rawValue }
    var name: String { switch self { case .print: "Printare 3D"; case .cad: "Arhitectură și CAD"; case .ar: "AR și prezentare"; case .art: "Blender și jocuri" } }
    var short: String { switch self { case .print: "Print"; case .cad: "CAD"; case .ar: "AR"; case .art: "Blender" } }
    var what: String {
        switch self {
        case .print: "Model închis, fără găuri, la scara ta"
        case .cad: "Cote, secțiuni 2D și nor de puncte"
        case .ar: "Îl trimiți și se vede direct pe telefon"
        case .art: "Model cu textură, gata de folosit"
        }
    }
    var icon: String { switch self { case .print: "printer.dotmatrix"; case .cad: "ruler"; case .ar: "arkit"; case .art: "cube.transparent" } }
    var formats: [FileKind] { switch self { case .print: [.stl, .threeMF, .obj]; case .cad: [.dxf, .pdf, .points, .obj]; case .ar: [.usdz, .glb]; case .art: [.glb, .obj, .ply] } }
}

enum FileKind: String, Identifiable {
    case stl, threeMF, obj, dxf, pdf, points, ply, usdz, glb
    var id: String { rawValue }
    var ext: String { switch self { case .threeMF: "3mf"; case .points: "ply"; default: rawValue } }
    var label: String { ext.uppercased() }
    var what: String {
        switch self {
        case .stl: "Doar forma, în milimetri. Se deschide în orice slicer."
        case .threeMF: "Forma, culorile și mărimea în mm, într-un singur fișier."
        case .obj: "Modelul 3D cu textură, într-un zip. Pentru SketchUp, Rhino și Blender."
        case .dxf: "Secțiuni 2D cotate, pentru AutoCAD și ArchiCAD."
        case .pdf: "Aceleași secțiuni, la scară, gata de tipărit."
        case .points: "Norul de puncte, cu culoare."
        case .ply: "Plasă cu culori, pentru MeshLab și Blender."
        case .usdz: "Pentru iPhone și iPad. Se deschide în AR din mesaj."
        case .glb: "Pentru web, Android, Blender, Unity și Unreal."
        }
    }
    var isDrawing: Bool { self == .dxf || self == .pdf }
}
