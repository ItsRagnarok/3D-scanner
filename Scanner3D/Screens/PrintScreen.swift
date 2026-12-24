import SceneKit
import SwiftUI
import ScanCore

enum Material: String, CaseIterable { case filament, resin
    var name: String { self == .filament ? "Filament" : "Rășină" }
    /// Thinnest wall that prints reliably, in metres.
    var wall: Float { self == .filament ? 0.0008 : 0.0004 }
    var density: Double { self == .filament ? 1.24 : 1.15 }
}

struct Printer: Hashable, Identifiable {
    var name: String
    /// Metres.
    var x, y, z: Float
    var id: String { name }
    static let all = [Printer(name: "256 × 256 × 256 mm", x: 0.256, y: 0.256, z: 0.256), Printer(name: "250 × 210 × 220 mm", x: 0.25, y: 0.21, z: 0.22), Printer(name: "220 × 220 × 250 mm", x: 0.22, y: 0.22, z: 0.25),
                      Printer(name: "180 × 180 × 180 mm", x: 0.18, y: 0.18, z: 0.18), Printer(name: "Rășină 153 × 87 × 165 mm", x: 0.153, y: 0.087, z: 0.165), Printer(name: "Rășină 218 × 123 × 220 mm", x: 0.218, y: 0.123, z: 0.22)]
}

struct PrintScreen: View {
    let scan: Scan
    let mesh: Mesh
    @AppStorage("printer") private var printerName = Printer.all[0].name
    @State private var stage = ModelStage()
    @State private var height: Double
    @State private var material = Material.filament
    @State private var ink = Color.white
    @State private var plate = false
    @State private var thicken = false
    /// Closed model at real size; thickness and volume are measured on it once.
    @State private var solid: Mesh?
    @State private var thin: Float?
    @State private var volume = 0.0
    @State private var area = 0.0
    @State private var closed = false
    @State private var exporting = false
    @State private var framed = false

    private let inks: [(String, Color)] = [("Alb", .white), ("Roșu", Color(hex: 0xD8362C)), ("Albastru", Color(hex: 0x2F62D9)), ("Grafit", Color(hex: 0x5A5D66))]

    init(scan: Scan, mesh: Mesh) {
        self.scan = scan; self.mesh = mesh
        _height = State(initialValue: scan.subject.printHeight)
        _plate = State(initialValue: scan.subject == .person)
    }

    private var printer: Printer { Printer.all.first { $0.name == printerName } ?? Printer.all[0] }
    private var scale: Float { Float(height) / 100 / max(mesh.bounds.size.y, 0.001) }
    private var tooThin: Bool { (thin ?? 1) * scale < material.wall }
    private var fits: Bool { let s = mesh.bounds.size * scale; return ((s.x <= printer.x && s.z <= printer.y) || (s.z <= printer.x && s.x <= printer.y)) && s.y + (plate ? 0.003 : 0) <= printer.z }

    var body: some View {
        ToolFrame(title: "Pregătire print", color: scan.subject.color) {
            ZStack {
                ModelView(stage: stage)
                if solid == nil { ProgressView("Închid modelul…").controlSize(.large) }
            }
        } bottom: {
            HStack { Text(Format.decimal(height, height.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1) + " cm").font(.title.bold()); Spacer(); Text("Scara " + Format.scale(scale)).fontWeight(.semibold) }
            Slider(value: $height, in: 3...30, step: 0.5).tint(.ink).accessibilityLabel("Înălțimea printului")
            HStack(spacing: 6) {
                Choice(options: Material.allCases.map { ($0, $0.name) }, value: $material)
                ForEach(inks, id: \.0) { name, c in
                    Button { ink = c } label: { Circle().fill(c).overlay(Circle().strokeBorder(Color(hex: 0x8B8D95), lineWidth: 1)).padding(4).overlay(Circle().strokeBorder(Color.ink, lineWidth: ink == c ? 2 : 0)).frame(width: 34, height: 44) }
                        .buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(ink == c ? .isSelected : [])
                }
            }
            VStack(spacing: 0) {
                row(closed || solid == nil, "Model închis, fără găuri") { Text(solid == nil ? "…" : closed ? "Da" : "Nu").fontWeight(.semibold) }
                row(!tooThin || thicken, tooThin && !thicken ? "Detalii sub \(Format.decimal(Double(material.wall) * 1000, 1)) mm" : "Cea mai subțire parte") {
                    if tooThin || thicken { Button(thicken ? "Îngroșat" : "Îngroașă") { thicken.toggle() }.fontWeight(.semibold).underline() }
                    else { Text(thin.map { Format.decimal(Double($0 * scale) * 1000, 1) + " mm" } ?? "…").fontWeight(.semibold) }
                }
                row(fits, fits ? "Încape pe pat" : "Nu încape pe pat") {
                    Menu { Picker("Imprimanta", selection: $printerName) { ForEach(Printer.all) { Text($0.name).tag($0.name) } } } label: { Text("\(Int(printer.x * 1000)) × \(Int(printer.y * 1000)) mm").fontWeight(.semibold).underline() }
                }
                Toggle(isOn: $plate) { Text("Bază plată de 3 mm").font(.subheadline) }.tint(.ink).frame(minHeight: 40)
                HStack { Text("Material, estimat").font(.subheadline); Spacer(); Text(solid == nil ? "…" : grams.map { "≈ \($0) g" } ?? "–").font(.subheadline.weight(.semibold)) }.frame(minHeight: 36)
            }
            Button("Alege fișierul") { exporting = true }.buttonStyle(MainButton()).disabled(solid == nil)
        }
        .task { await prepare() }
        .onChange(of: [height, plate ? 1 : 0, thicken ? 1 : 0]) { draw() }
        .onChange(of: material) { draw() }
        .onChange(of: ink) { draw() }
        .onChange(of: printerName) { framed = false; draw() }
        .sheet(isPresented: $exporting) { if let solid { ExportScreen(scan: scan, mesh: ready(solid), only: Purpose.print.formats) } }
    }

    /// Shell of 1.2 mm and 15% infill for filament, solid for resin.
    private var grams: Int? {
        // A tangled scan has no believable volume: better no number than a wrong one.
        let b = mesh.bounds.size
        guard volume > Double(b.x * b.y * b.z) * 0.02 else { return nil }
        let k = Double(scale), v = volume * k * k * k * 1e6, wall = min(v, area * k * k * 1e4 * 0.12)
        return max(1, Int(((material == .filament ? wall + (v - wall) * 0.15 : v) * material.density).rounded()))
    }

    private func row<V: View>(_ good: Bool, _ text: String, @ViewBuilder value: () -> V) -> some View {
        HStack(spacing: 10) {
            Image(systemName: good ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(.white, good ? Color.ink : Color(hex: 0xC2410C)).font(.title3).accessibilityLabel(good ? "În regulă" : "Atenție")
            Text(text)
            Spacer()
            value()
        }
        .font(.subheadline).frame(minHeight: 40)
    }

    private func prepare() async {
        let m = mesh, s = scan, wall = Float(0.002) / max(scale, 1e-6)
        let r = await Task.detached(priority: .userInitiated) { () -> (Mesh, Float?, Double, Double, Bool) in
            var p = m.printable(floor: s.hasFloor ? 0 : nil, reach: max(0.03, s.voxel * 6), wall: s.subject.isSurface ? wall : nil)
            if p.triangleCount > 400_000 { p = p.simplified(to: 400_000) }
            return (p, p.thinnest(), abs(p.volume), p.area, p.isClosed)
        }.value
        (solid, thin, volume, area, closed) = r
        draw()
    }

    /// The model as it will be printed, in real metres.
    private func ready(_ m: Mesh) -> Mesh {
        var p = m
        if thicken, let thin { p = p.thickened(by: max(0, (material.wall / scale - thin) / 2)) }
        p = p.transformed(scale: scale)
        let b = p.bounds
        p = p.transformed(offset: Vec3(-b.center.x, -b.min.y, -b.center.z))
        guard plate else { return p }
        // The plate reaches half a millimetre into the feet, so the slicer joins the two.
        let s = p.bounds.size, e: Float = 0.004
        p = p.transformed(offset: Vec3(0, 0.0025, 0))
        p.append(.box(Bounds(min: Vec3(-s.x / 2 - e, 0, -s.z / 2 - e), max: Vec3(s.x / 2 + e, 0.003, s.z / 2 + e))))
        return p
    }

    private func draw() {
        guard let solid else { return }
        stage.show(ready(solid), look: .clay, tint: UIColor(ink), ground: false)
        let x = printer.x / 2, z = printer.y / 2, bed = SCNBox(width: CGFloat(printer.x), height: 0.002, length: CGFloat(printer.y), chamferRadius: 0.0005)
        bed.firstMaterial!.lightingModel = .lambert
        bed.firstMaterial!.diffuse.contents = UIColor(Color(hex: 0x2A2C33))
        let plateNode = SCNNode(geometry: bed)
        plateNode.simdPosition = Vec3(0, -0.0013, 0)
        var lines: [Vec3] = []
        for i in stride(from: Float(0), through: x, by: 0.02) { for s in [i, -i] { lines += [Vec3(s, 0, -z), Vec3(s, 0, z)] } }
        for i in stride(from: Float(0), through: z, by: 0.02) { for s in [i, -i] { lines += [Vec3(-x, 0, s), Vec3(x, 0, s)] } }
        stage.decorate([plateNode, SCNNode(geometry: .lines(lines, UIColor(white: 1, alpha: 0.18)))])
        if !framed { framed = true; stage.frameBed(printer) }
    }
}

extension ModelStage {
    /// Shows the bed with room for the tallest print.
    func frameBed(_ p: Printer) {
        let at = Vec3(0, 0.07, 0), d: Float = max(p.x, p.y) * 2.35
        camera.simdTransform = Pose.looking(from: at + normalize(Vec3(0.5, 0.42, 0.8)) * d, to: at).matrix
        camera.camera!.zNear = 0.01; camera.camera!.zFar = 5
    }
}
