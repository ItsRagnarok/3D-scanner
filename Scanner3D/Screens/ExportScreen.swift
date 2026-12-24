import SwiftUI
import ScanCore

struct ExportScreen: View {
    let scan: Scan
    let mesh: Mesh
    let kinds: [FileKind]
    let cuts: [Side: Double]
    let model: Model?
    let album: Album?
    @Environment(\.dismiss) private var dismiss
    @State private var kind: FileKind
    @State private var detail = 1
    @State private var busy = false
    @State private var made: (url: URL, size: String)?
    @State private var problem: String?

    init(scan: Scan, mesh: Mesh, model: Model? = nil, album: Album? = nil, only: [FileKind]? = nil, cuts: [Side: Double] = [:]) {
        self.model = model; self.album = album
        self.scan = scan; self.mesh = mesh; self.cuts = cuts
        kinds = only ?? scan.purpose.formats
        _kind = State(initialValue: kinds[0])
    }

    private var budget: Int { min(mesh.triangleCount, [30_000, 150_000, .max][detail]) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if let made { ready(made.url, made.size) } else { choose }
            }
            .padding(18).frame(maxHeight: .infinity, alignment: .top)
            .background(.white).foregroundStyle(Color.ink)
            .navigationTitle(made == nil ? "Ce fișier vrei?" : "Fișierul e gata").navigationBarTitleDisplayMode(.large)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Închide", systemImage: "xmark") { dismiss() } } }
        }
        .tint(.ink)
        .alert("Nu am putut crea fișierul", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("Am înțeles") {} } message: { Text(problem ?? "") }
    }

    @ViewBuilder private var choose: some View {
        ForEach(kinds) { k in
            Button { kind = k } label: {
                HStack(spacing: 14) {
                    Text(k.label).font(.title3.bold()).frame(width: 64, alignment: .leading)
                    Text(k.what).font(.subheadline).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Dot(on: k == kind)
                }
                .padding(14).background(RoundedRectangle(cornerRadius: 20).fill(k == kind ? scan.subject.color : Color.field))
            }
            .buttonStyle(.plain).accessibilityAddTraits(k == kind ? .isSelected : [])
        }
        if !kind.isDrawing {
            HStack { Text("Detaliu").fontWeight(.semibold); Spacer(); Text(Format.count(budget) + " triunghiuri" + (kind == .stl ? ", " + Files.size(84 + 50 * budget) : "")).font(.subheadline) }.padding(.top, 6)
            Choice(options: [(0, "Ușor"), (1, "Mediu"), (2, "Maxim")], value: $detail)
        }
        Spacer()
        Button { make() } label: { if busy { ProgressView().tint(.white) } else { Text("Creează \(kind.label)") } }.buttonStyle(MainButton()).disabled(busy)
    }

    @ViewBuilder private func ready(_ url: URL, _ size: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "doc.fill").font(.title)
            VStack(alignment: .leading) { Text(url.lastPathComponent).fontWeight(.semibold); Text(size).font(.subheadline) }
            Spacer()
        }
        .padding(18).background(RoundedRectangle(cornerRadius: 20).fill(scan.subject.color))
        Text("Îl poți salva în Fișiere, trimite prin AirDrop sau Mail, ori deschide direct în aplicația de print.").foregroundStyle(Color.quiet)
        Spacer()
        ShareLink(item: url) { Text("Trimite sau salvează") }.buttonStyle(MainButton())
        Button("Alt fișier") { made = nil }.buttonStyle(SoftButton())
    }

    private func make() {
        busy = true
        let m = mesh, k = kind, s = scan, n = budget, c = cuts, painted = model, photos = album
        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) { try Files.make(k, m, scan: s, triangles: n, cuts: c, painted: painted, album: photos) }.value
                let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                made = (url, Files.size(bytes))
            } catch { problem = error.localizedDescription }
            busy = false
        }
    }
}
