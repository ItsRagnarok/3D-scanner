import SwiftUI
import ScanCore

struct ModelScreen: View {
    @EnvironmentObject private var library: Library
    @Binding var path: [Route]
    @State private var scan: Scan
    @State private var model: Model?
    @State private var painting = false
    @State private var raw: URL?
    @State private var packing = false
    @State private var asking = false
    @AppStorage("calmed") private var calmed = ""
    @State private var stage = ModelStage()
    @State private var look = Look.color
    @State private var tool: Tool?
    @State private var missing = false
    @State private var renaming = false
    @State private var title = ""

    enum Tool: String, Identifiable { case measure, edit, plan, ar, print, export; var id: String { rawValue } }

    init(scan: Scan, path: Binding<[Route]>) { _scan = State(initialValue: scan); _path = path }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if model == nil { ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else { ModelCanvas(stage: stage, pitch: scan.subject.pitch) }
                if painting || packing { ProgressView(painting ? "Pun culorile din nou…" : "Adun datele…").padding(18).background(RoundedRectangle(cornerRadius: 20).fill(.white)) }
            }
            if library.hasSources(scan), calmed != scan.id.uuidString, model != nil {
                HStack(spacing: 12) {
                    Text("Nu a ieșit bine?").fontWeight(.semibold)
                    Spacer()
                    Button("Trimite-o pentru reglaj") { asking = true }.fontWeight(.semibold).underline().frame(minHeight: 44)
                    Button { calmed = scan.id.uuidString } label: { Image(systemName: "xmark").frame(width: 32, height: 44) }.accessibilityLabel("Ascunde")
                }
                .font(.subheadline).foregroundStyle(look.isDark ? .white : Color.ink).padding(.horizontal, 20).padding(.bottom, 4)
            }
            Panel(spacing: 14) {
                Choice(options: Look.allCases.map { ($0, $0.name) }, value: $look)
                HStack(spacing: 8) {
                    button("Măsoară", "ruler", .measure)
                    button("Editează", "crop", .edit)
                    button("Secțiuni", "square.split.bottomrightquarter", .plan)
                    button("În AR", "arkit", .ar)
                }
                Button(scan.purpose == .print ? "Pregătește printul 3D" : "Exportă") { tool = scan.purpose == .print ? .print : .export }.buttonStyle(MainButton())
            }
            .disabled(model == nil || painting)
        }
        .background((look.isDark ? Color.ink : scan.subject.color).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { Text(scan.title).font(.headline).foregroundStyle(look.isDark ? .white : Color.ink).lineLimit(1) }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Scop", selection: $scan.purpose) { ForEach(Purpose.allCases) { Text($0.name).tag($0) } }
                    Button("Redenumește", systemImage: "pencil") { title = scan.title; renaming = true }
                    Button("Exportă alt fișier", systemImage: "square.and.arrow.up") { tool = .export }
                    if library.hasSources(scan) { Button("Trimite scanarea pentru reglaj", systemImage: "wrench.adjustable") { asking = true } }
                } label: { Label("Mai multe", systemImage: "ellipsis") }
            }
        }
        .toolbarBackground(look.isDark ? Color.ink : scan.subject.color, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(look.isDark ? .dark : .light, for: .navigationBar)
        .tint(look.isDark ? .white : .ink)
        .statusBarHidden(look.isDark)
        .task {
            guard model == nil else { return }
            model = await library.model(scan)
            missing = model == nil
            redraw()
            #if targetEnvironment(simulator)
            tool = Tool(rawValue: Demo.screen)
            if let l = Look(rawValue: Demo.screen) { look = l }
            #endif
        }
        .onChange(of: look) { redraw() }
        .onChange(of: scan.purpose) { Task { try? await library.save(scan) } }
        .confirmationDialog("Fișierul conține forma scanată și fotografiile făcute în timpul scanării. Trimite-l doar cui ai încredere.", isPresented: $asking, titleVisibility: .visible) {
            Button("Pregătește fișierul") { packing = true; Task { raw = try? await library.raw(scan); packing = false } }
        }
        .sheet(item: $raw) { ShareSheet(url: $0).presentationDetents([.medium, .large]) }
        .alert("Nume", isPresented: $renaming) {
            TextField("Nume", text: $title)
            Button("Salvează") { if !title.trimmingCharacters(in: .whitespaces).isEmpty { scan.title = title; Task { try? await library.save(scan) } } }
            Button("Renunță", role: .cancel) {}
        }
        .alert("Modelul nu se poate deschide", isPresented: $missing) { Button("Înapoi") { path.removeAll() } } message: { Text("Fișierul lipsește sau e stricat.") }
        .fullScreenCover(item: $tool) { t in
            if let model {
                let mesh = model.mesh
                switch t {
                case .measure: MeasureScreen(scan: scan, mesh: mesh)
                case .edit: EditScreen(scan: scan, mesh: mesh) { m in
                    self.model = Model(mesh: m)
                    scan.size = m.bounds.size
                    redraw()
                    painting = true
                    let album = library.album(scan)
                    Task {
                        let p = await Task.detached(priority: .userInitiated) { album.paint(m) }.value
                        self.model = p
                        painting = false
                        redraw()
                        try? await library.save(scan, model: p)
                    }
                }
                case .plan: PlanScreen(scan: scan, mesh: mesh)
                case .ar: ARScreen(scan: scan, model: model)
                case .print: PrintScreen(scan: scan, mesh: mesh)
                case .export: ExportScreen(scan: scan, mesh: mesh, model: model, album: library.album(scan))
                }
            }
        }
    }

    private func redraw() { if let model { stage.show(model, look: look, inside: scan.subject == .room) } }

    private func button(_ name: String, _ icon: String, _ t: Tool) -> some View {
        Button { tool = t } label: {
            VStack(spacing: 7) { Image(systemName: icon).font(.title2); Text(name).font(.footnote.weight(.medium)) }.frame(maxWidth: .infinity, minHeight: 66).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Frame shared by the tools: title, close button, model above, panel below.
struct ToolFrame<Top: View, Bottom: View>: View {
    let title: String
    let color: Color
    @ViewBuilder var top: Top
    @ViewBuilder var bottom: Bottom
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).font(.headline)
                HStack {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 46, height: 46).background(Circle().fill(color == .white ? Color.field : .white)) }.accessibilityLabel("Închide")
                    Spacer()
                }
            }
            .padding(.horizontal, 16).padding(.top, 4)
            top.frame(maxWidth: .infinity, maxHeight: .infinity)
            Panel(spacing: 14) { bottom }
        }
        .foregroundStyle(Color.ink)
        .background(color.ignoresSafeArea())
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
