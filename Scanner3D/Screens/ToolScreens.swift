import QuickLook
import ARKit
import SwiftUI
import ScanCore

// MARK: Measure

struct MeasureScreen: View {
    let scan: Scan
    let mesh: Mesh
    @State private var stage = ModelStage()
    @State private var points: [Vec3] = []

    var body: some View {
        ToolFrame(title: "Măsoară", color: scan.subject.color) {
            ModelCanvas(stage: stage, pitch: max(0.2, scan.subject.pitch), fill: 0.72) { p in
                points = points.count == 2 ? [p] : points + [p]
                mark()
            }
        } bottom: {
            HStack {
                size("Înălțime", mesh.bounds.size.y); size("Lățime", mesh.bounds.size.x); size("Adâncime", mesh.bounds.size.z)
            }
            HStack {
                Text(points.count == 2 ? "Între cele două puncte" : points.count == 1 ? "Atinge al doilea punct" : "Atinge două puncte pe model").fontWeight(.semibold)
                Spacer()
                if points.count == 2 { Text(Format.length(length(points[1] - points[0]))).font(.title3.bold()) }
            }
            .padding(.horizontal, 16).frame(minHeight: 54).background(RoundedRectangle(cornerRadius: 20).fill(scan.subject.color))
            Button("Măsoară din nou") { points = []; mark() }.buttonStyle(SoftButton()).disabled(points.isEmpty)
        }
        .onAppear {
            stage.show(mesh, look: .clay, inside: scan.subject == .room)
            #if targetEnvironment(simulator)
            let b = mesh.bounds, rays = RayCaster(mesh), y = b.min.y + b.size.y * 0.55
            points = [Float(-0.2), 0.2].compactMap { k in let o = Vec3(b.center.x + b.size.x * k * 0.5, y, b.max.z + 1); return rays.hit(o, Vec3(0, 0, -1)).map { o - Vec3(0, 0, $0) } }
            #endif
            mark()
        }
    }

    private func size(_ name: String, _ v: Float) -> some View {
        VStack(alignment: .leading) { Text(name).font(.footnote).foregroundStyle(Color.quiet); Text(Format.length(v)).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.7) }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func mark() {
        let b = mesh.bounds, r = length(b.size) * 0.0035, blue = UIColor(Color.marker), ink = UIColor(Color.ink), gap = length(b.size) * 0.04
        // Size lines along three edges of the box.
        let o = Vec3(b.min.x - gap, b.min.y, b.max.z + gap)
        var n = [ModelStage.rod(o, o + Vec3(b.size.x + gap, 0, 0), r * 0.6, ink, onTop: false), ModelStage.rod(o, o - Vec3(0, 0, b.size.z + gap), r * 0.6, ink, onTop: false), ModelStage.rod(o, o + Vec3(0, b.size.y, 0), r * 0.6, ink, onTop: false)]
        n += points.map { ModelStage.dot($0, r * 2.4, blue) }
        if points.count == 2, points[0] != points[1] { n.append(ModelStage.rod(points[0], points[1], r, blue)) }
        stage.decorate(n)
    }
}

// MARK: Edit

struct EditScreen: View {
    let scan: Scan
    let save: (Mesh) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var stage = ModelStage()
    @State private var base: Mesh
    @State private var shown: Mesh
    @State private var tool = Tool.crop
    @State private var side = Cut.bottom
    @State private var amount: [Cut: Double] = [:]
    @State private var openings: Int?
    @State private var busy = false
    @State private var job = 0

    enum Tool: CaseIterable { case crop, holes, smooth, simple }
    enum Cut: String, CaseIterable, Identifiable { case bottom = "Jos", top = "Sus", left = "Stânga", right = "Dreapta", front = "Față", back = "Spate"; var id: String { rawValue } }

    init(scan: Scan, mesh: Mesh, save: @escaping (Mesh) -> Void) {
        self.scan = scan; self.save = save
        _base = State(initialValue: mesh); _shown = State(initialValue: mesh)
    }

    var body: some View {
        ToolFrame(title: "Editează", color: scan.subject.color) {
            ModelCanvas(stage: stage, pitch: scan.subject.pitch).overlay { if busy { ProgressView().controlSize(.large) } }
        } bottom: {
            Choice(options: [(.crop, "Decupează"), (.holes, "Găuri"), (.smooth, "Netezește"), (.simple, "Simplifică")], value: $tool)
            Group {
                switch tool {
                case .crop:
                    Choice(options: Cut.allCases.map { ($0, $0.rawValue) }, value: $side)
                    Slider(value: Binding(get: { amount[side] ?? 0 }, set: { amount[side] = $0 }), in: 0...0.95) { editing in if !editing { crop() } }.tint(.ink).accessibilityLabel("Cât tai din partea aleasă")
                case .holes:
                    Text(openings == nil ? "Caut găurile…" : openings == 0 ? "Modelul nu are găuri" : openings == 1 ? "O gaură, marcată cu albastru" : "\(openings!) găuri, marcate cu albastru").font(.headline)
                    Button("Închide-le pe toate") { change { $0.closeOpenings() } }.buttonStyle(SoftButton(fill: scan.subject.color)).disabled((openings ?? 0) == 0)
                case .smooth:
                    Text("Scoate zgomotul senzorului. Prea mult șterge detaliile.").font(.callout)
                    Button("Netezește o dată") { change { $0.smooth(passes: 3) } }.buttonStyle(SoftButton(fill: scan.subject.color))
                case .simple:
                    Text("\(Format.count(shown.triangleCount)) triunghiuri").font(.headline)
                    Button("Redu la jumătate") { let n = shown.triangleCount / 2; change { $0 = $0.simplified(to: n) } }.buttonStyle(SoftButton(fill: scan.subject.color)).disabled(shown.triangleCount < 1000)
                }
            }
            HStack(spacing: 8) {
                Button("Ia de la capăt") { shown = base; amount = [:]; redraw() }.buttonStyle(SoftButton()).disabled(!changed)
                Button("Salvează") { save(shown); dismiss() }.buttonStyle(MainButton()).disabled(!changed || shown.isEmpty)
            }
        }
        .disabled(busy)
        .onAppear {
            #if targetEnvironment(simulator)
            tool = .holes
            #endif
            redraw()
        }
        .onChange(of: tool) { if amount.values.contains(where: { $0 > 0 }) { amount = [:]; croppedFrom = nil }; redraw() }
    }

    private var changed: Bool { shown.triangleCount != base.triangleCount || shown.positions != base.positions }
    @State private var croppedFrom: Mesh?

    private func crop() {
        let from = croppedFrom ?? shown, cuts = amount
        croppedFrom = from
        change(from) { m in
            let b = m.bounds, s = b.size
            for (c, v) in cuts where v > 0 {
                let v = Float(v)
                switch c {
                case .bottom: m = m.cut(.y, at: b.min.y + s.y * v, keepAbove: true)
                case .top: m = m.cut(.y, at: b.max.y - s.y * v, keepAbove: false)
                case .left: m = m.cut(.x, at: b.min.x + s.x * v, keepAbove: true)
                case .right: m = m.cut(.x, at: b.max.x - s.x * v, keepAbove: false)
                case .front: m = m.cut(.z, at: b.max.z - s.z * v, keepAbove: false)
                case .back: m = m.cut(.z, at: b.min.z + s.z * v, keepAbove: true)
                }
            }
        }
    }

    private func change(_ from: Mesh? = nil, _ f: @escaping @Sendable (inout Mesh) -> Void) {
        let m = from ?? shown
        busy = true
        Task {
            let r = await Task.detached(priority: .userInitiated) { var c = m; f(&c); return c }.value
            if r.isEmpty { amount[side] = 0 } else { shown = r }
            busy = false
            redraw()
        }
    }

    private func redraw() {
        stage.show(shown, look: tool == .simple ? .wire : .color, inside: scan.subject == .room, holes: tool == .holes && scan.subject != .room)
        openings = nil
        job += 1
        let m = shown, n = job
        Task {
            let c = await Task.detached { m.openings().count }.value
            if n == job { openings = c }
        }
    }
}

// MARK: Sections

struct PlanScreen: View {
    let scan: Scan
    let mesh: Mesh
    @State private var side: Side
    @State private var at: [Side: Double] = [:]
    @State private var outlines: [Outline] = []
    @State private var exporting = false

    init(scan: Scan, mesh: Mesh) {
        self.scan = scan; self.mesh = mesh
        _side = State(initialValue: scan.subject == .room || scan.subject == .building ? .top : .front)
    }

    private var cut: Drawing.Cut { Drawing.Cut(mesh: mesh, side: side, share: at[side] ?? Drawing.start(side)) }

    var body: some View {
        ToolFrame(title: "Secțiuni", color: .white) {
            sheet(outlines).padding(16).accessibilityLabel("Secțiune, \(Format.length(cut.size.x)) pe \(Format.length(cut.size.y))")
        } bottom: {
            Choice(options: [(.top, "Sus"), (.front, "Față"), (.side, "Lateral")], value: $side)
            HStack { Text(side == .top ? "Înălțimea tăieturii" : "Unde tai").font(.callout); Spacer(); Text(Format.length(cut.level - cut.low)).fontWeight(.semibold).monospacedDigit() }
            Slider(value: Binding(get: { at[side] ?? Drawing.start(side) }, set: { at[side] = $0 }), in: 0.02...0.98).tint(.ink).accessibilityLabel("Locul tăieturii")
            Button("Exportă desenul") { exporting = true }.buttonStyle(MainButton())
        }
        .onChange(of: cut.level, initial: true) { outlines = cut.outlines(scan.voxel) }
        .onChange(of: side) { outlines = cut.outlines(scan.voxel) }
        .sheet(isPresented: $exporting) { ExportScreen(scan: scan, mesh: mesh, only: [.dxf, .pdf], cuts: at) }
    }

    /// The lines are passed in, so that the canvas redraws when they change.
    private func sheet(_ lines: [Outline]) -> some View { Canvas { g, size in draw(g, size, lines) } }

    private func draw(_ g: GraphicsContext, _ size: CGSize, _ outlines: [Outline]) {
        let c = cut, room = CGSize(width: size.width - 70, height: size.height - 70), k = min(room.width / CGFloat(c.size.x), room.height / CGFloat(c.size.y))
        let w = CGFloat(c.size.x) * k, h = CGFloat(c.size.y) * k, x0 = 50 + (room.width - w) / 2, y0 = 10 + (room.height - h) / 2
        func p(_ v: SIMD2<Float>) -> CGPoint { CGPoint(x: x0 + CGFloat(v.x - c.origin.x) * k, y: y0 + h - CGFloat(v.y - c.origin.y) * k) }
        for o in outlines {
            var q = Path()
            q.addLines(o.points.map(p))
            if o.closed { q.closeSubpath(); g.fill(q, with: .color(scan.subject.color.opacity(0.35))) }
            g.stroke(q, with: .color(.ink), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        }
        var d = Path()
        for (a, b) in [(CGPoint(x: x0, y: y0 + h + 26), CGPoint(x: x0 + w, y: y0 + h + 26)), (CGPoint(x: x0, y: y0 + h + 8), CGPoint(x: x0, y: y0 + h + 32)), (CGPoint(x: x0 + w, y: y0 + h + 8), CGPoint(x: x0 + w, y: y0 + h + 32)),
                       (CGPoint(x: x0 - 26, y: y0), CGPoint(x: x0 - 26, y: y0 + h)), (CGPoint(x: x0 - 32, y: y0), CGPoint(x: x0 - 8, y: y0)), (CGPoint(x: x0 - 32, y: y0 + h), CGPoint(x: x0 - 8, y: y0 + h))] { d.move(to: a); d.addLine(to: b) }
        g.stroke(d, with: .color(.ink), lineWidth: 1.2)
        func tag(_ t: String, _ at: CGPoint, turn: Bool) {
            var g = g
            let r = g.resolve(Text(t).font(.footnote.weight(.semibold)).foregroundStyle(.white)), s = r.measure(in: size)
            g.translateBy(x: at.x, y: at.y)
            if turn { g.rotate(by: .degrees(-90)) }
            g.fill(Path(roundedRect: CGRect(x: -s.width / 2 - 9, y: -13, width: s.width + 18, height: 26), cornerRadius: 13), with: .color(.ink))
            g.draw(r, at: .zero)
        }
        tag(Format.length(c.size.x), CGPoint(x: x0 + w / 2, y: y0 + h + 26), turn: false)
        tag(Format.length(c.size.y), CGPoint(x: x0 - 26, y: y0 + h / 2), turn: true)
    }
}

// MARK: AR

struct ARScreen: View {
    let scan: Scan
    let model: Model
    private var mesh: Mesh { model.mesh }
    @State private var stage = ModelStage()
    @State private var scale: Float
    @State private var file: URL?
    @State private var busy = false
    @State private var problem: String?

    init(scan: Scan, model: Model) { self.scan = scan; self.model = model; _scale = State(initialValue: 1 / scan.subject.scales[1]) }

    var body: some View {
        ToolFrame(title: "În AR", color: scan.subject.color) {
            ModelCanvas(stage: stage, pitch: scan.subject.pitch)
        } bottom: {
            HStack(alignment: .firstTextBaseline) { Text("La ce scară?").font(.title3.bold()); Spacer(); Text(Format.length(mesh.bounds.size.y * scale) + " înălțime").foregroundStyle(Color.quiet) }
            HStack(spacing: 8) {
                ForEach(scan.subject.scales, id: \.self) { n in
                    Button(Format.scale(1 / n)) { scale = 1 / n }.buttonStyle(SoftButton(fill: scale == 1 / n ? scan.subject.color : Color.field)).accessibilityAddTraits(scale == 1 / n ? .isSelected : [])
                }
            }
            Button { open() } label: { if busy { ProgressView().tint(.white) } else { Text("Pune-l în cameră") } }.buttonStyle(MainButton()).disabled(busy)
        }
        .onAppear { stage.show(model, look: .color, inside: scan.subject == .room) }
        .fullScreenCover(item: $file) { ARPreview(url: $0).ignoresSafeArea() }
        .alert("Nu a mers", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("Am înțeles") {} } message: { Text(problem ?? "") }
    }

    private func open() {
        busy = true
        let m = model, k = scale, name = Files.safe(scan.title)
        Task {
            do { file = try await Task.detached(priority: .userInitiated) { var c = m.isPainted ? m : Model(mesh: m.mesh.simplified(to: 150_000)); c.mesh = c.mesh.transformed(scale: k); return try Files.usdz(c, name: name) }.value } catch { problem = error.localizedDescription }
            busy = false
        }
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

private struct ARPreview: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Source { Source(url) }
    func makeUIViewController(context: Context) -> UINavigationController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        c.delegate = context.coordinator
        context.coordinator.controller = c
        c.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak c] _ in c?.dismiss(animated: true) })
        return UINavigationController(rootViewController: c)
    }
    func updateUIViewController(_ c: UINavigationController, context: Context) {}

    final class Source: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        let url: URL
        weak var controller: QLPreviewController?
        init(_ u: URL) { url = u }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            let item = ARQuickLookPreviewItem(fileAt: url)
            item.allowsContentScaling = false // the chosen scale is the point
            return item
        }
    }
}
