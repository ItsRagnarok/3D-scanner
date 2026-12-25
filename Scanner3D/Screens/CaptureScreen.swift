import SwiftUI
import ScanCore

struct CaptureScreen: View {
    let subject: Subject
    let purpose: Purpose
    let done: (Scan?) -> Void
    @EnvironmentObject private var library: Library
    @StateObject private var session: ScanSession
    @State private var onlyLidar = true
    @AppStorage("vibrates") private var vibrates = true
    @AppStorage("beeps") private var beeps = false
    @State private var step: Int?
    @State private var progress: Mesh?
    @State private var leaving = false
    @State private var problem: String?

    init(subject: Subject, purpose: Purpose, face: Bool, done: @escaping (Scan?) -> Void) {
        self.subject = subject; self.purpose = purpose; self.done = done
        _session = StateObject(wrappedValue: ScanSession(subject: subject, face: face))
    }

    var body: some View {
        Group {
            if let step { ProcessView(subject: subject, step: step, mesh: progress) }
            else if let t = session.trouble { trouble(t) }
            else { live }
        }
        .statusBarHidden(step == nil)
        .onAppear { session.open(); start() }
        .onChange(of: [vibrates, beeps], initial: true) { session.buzzer.vibrates = vibrates; session.buzzer.beeps = beeps }
        .onDisappear { session.close() }
        .alert("Nu a ieșit", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil; done(nil) } })) { Button("Am înțeles") {} } message: { Text(problem ?? "") }
    }

    private var live: some View {
        ZStack {
            LiveView(session: session).ignoresSafeArea()
            if session.phase != .paused, let r = session.reading { GuideOverlay(reading: r, reach: session.reach, color: subject.color) }
            VStack {
                HStack {
                    round("xmark", "Închide") { if session.phase == .aiming { done(nil) } else { leaving = true } }
                    Spacer()
                    HStack(spacing: 9) {
                        Circle().fill(session.reading?.color(subject.color) ?? .gray).frame(width: 10, height: 10)
                        Text((session.face ? "TrueDepth: " : "LiDAR: ") + (session.reading.map { Format.near($0.distance) } ?? "–")).font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                    .foregroundStyle(.white).padding(.horizontal, 18).frame(height: 46).background(Capsule().fill(Color.ink))
                    Spacer()
                    round(onlyLidar ? "eye" : "circle.grid.3x3.fill", onlyLidar ? "Arată imaginea camerei" : "Arată doar ce vede LiDAR-ul") { onlyLidar.toggle(); session.stage.onlyLidar = onlyLidar }
                }
                .padding(.horizontal, 16)
                HStack {
                    Spacer()
                    Menu {
                        Toggle("Vibrații", systemImage: "iphone.radiowaves.left.and.right", isOn: $vibrates)
                        Toggle("Sunete", systemImage: "speaker.wave.2", isOn: $beeps)
                    } label: {
                        Image(systemName: vibrates ? "iphone.radiowaves.left.and.right" : beeps ? "speaker.wave.2.fill" : "bell.slash").font(.body.weight(.semibold))
                            .foregroundStyle(vibrates || beeps ? Color.ink : .white).frame(width: 46, height: 46).background(Circle().fill(vibrates || beeps ? .white : Color.ink))
                    }
                    .accessibilityLabel("Avertizări prin vibrații și sunete")
                }
                .padding(.horizontal, 16).padding(.top, 6)
                Spacer()
                controls
            }
        }
        .background(Color.ink)
        .confirmationDialog("Renunți la scanare? Ce ai scanat până acum se pierde.", isPresented: $leaving, titleVisibility: .visible) { Button("Renunță", role: .destructive) { done(nil) } }
    }

    private var controls: some View {
        Panel(dark: true) {
            VStack(spacing: 2) {
                Text(title).font(.title3.bold())
                Text(detail).font(.footnote).foregroundStyle(Color(hex: 0xC9CAD1)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 62)
            .accessibilityElement(children: .combine)
            HStack {
                gauge.frame(maxWidth: .infinity, alignment: .leading)
                Button { session.toggle() } label: {
                    ZStack {
                        Circle().strokeBorder(.white, lineWidth: 4)
                        RoundedRectangle(cornerRadius: session.phase == .scanning ? 9 : 30).fill(subject.color).frame(width: session.phase == .scanning ? 32 : 62, height: session.phase == .scanning ? 32 : 62)
                    }
                    .frame(width: 82, height: 82).animation(.snappy, value: session.phase)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(session.phase == .scanning ? "Pauză" : "Scanează")
                Button { finish() } label: { Text("Gata").font(.headline).foregroundStyle(session.canFinish ? Color.ink : .white).padding(.horizontal, 24).frame(height: 52).background(Capsule().fill(session.canFinish ? .white : Color(hex: 0x3A3C44))) }
                    .buttonStyle(.plain).disabled(!session.canFinish).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    @ViewBuilder private var gauge: some View {
        if let p = session.progress {
            ZStack {
                Canvas { g, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2), n = ScanSession.sectors
                    for i in 0..<n {
                        // Straight ahead of the subject is at the bottom, as seen from above.
                        let a = Double(i) / Double(n) * 2 * .pi
                        var q = Path()
                        q.addArc(center: c, radius: 38, startAngle: .radians(.pi / 2 - a - 0.02), endAngle: .radians(.pi / 2 - a - 2 * .pi / Double(n) + 0.02), clockwise: true)
                        g.stroke(q, with: .color(session.covered[i] ? subject.color : Color(hex: 0x4A4C55)), lineWidth: 7)
                    }
                    let a = Double(session.heading), at = CGPoint(x: c.x + sin(a) * 26, y: c.y + cos(a) * 26)
                    g.fill(Path(ellipseIn: CGRect(x: at.x - 4, y: at.y - 4, width: 8, height: 8)), with: .color(.white))
                }
                Text("\(Int(p * 100))%").font(.callout.bold()).monospacedDigit()
            }
            .frame(width: 88, height: 88)
            .accessibilityElement(children: .ignore).accessibilityLabel("Scanat \(Int(p * 100)) la sută")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text(Format.decimal(session.area, 0) + " m²").font(.title3.bold()).monospacedDigit()
                Text("scanați").font(.footnote).foregroundStyle(Color(hex: 0xC9CAD1))
            }
        }
    }

    private var title: String {
        if session.phase == .paused, session.hint != .done { return "Pauză" }
        switch session.hint {
        case .aim: return session.face ? "Privește spre telefon" : session.recipe.reach == nil ? "Îndreaptă telefonul spre perete" : "Pune cercul pe \(session.subject == .person ? "persoană" : session.subject == .model ? "machetă" : "obiect")"
        case .go: return "Distanță perfectă"
        case .dark: return "Prea întuneric"
        case .up: return "Ridică telefonul"
        case .down: return "Coboară telefonul"
        case .floor: return session.subject == .person ? "Arată-mi podeaua" : "Arată-mi masa"
        case .slower: return "Mai încet"
        case .closer, .farther: return session.reading?.advice ?? "Potrivește distanța"
        case .lost: return "Am pierdut poziția"
        case .faceLost: return "Nu văd fața"
        case .full: return "Memorie plină"
        case .nearly: return "Mai e puțin"
        case .done: return "Ai acoperit tot"
        }
    }
    private var detail: String {
        if session.phase == .aiming { return session.reading?.zone == .perfect ? "Apasă butonul din mijloc ca să începi." : "Distanța perfectă e \(session.reach.text)." }
        if session.phase == .paused, session.hint != .done { return "Apasă butonul ca să continui de unde ai rămas." }
        switch session.hint {
        case .floor: return "Coboară telefonul o clipă, apoi încadrează din nou."
        case .slower: return "La viteza asta cadrele nu se potrivesc între ele."
        case .up: return "Lipsește partea de sus. Mai fă un tur cu telefonul mai sus."
        case .down: return "Lipsește partea de jos. Mai fă un tur cu telefonul mai jos."
        case .dark: return "Aprinde o lumină, altfel se pierd detaliile și culoarea."
        case .closer: return "Prea departe. Distanța perfectă e \(session.reach.text)."
        case .farther: return "Prea aproape. Distanța perfectă e \(session.reach.text)."
        case .lost: return "Îndreaptă telefonul spre o zonă deja scanată."
        case .faceLost: return "Ține fața în cadru, cu lumină pe ea."
        case .full: return "Apasă Gata ca să construiesc modelul."
        case .done: return "Mai poți trece pe unde e gol, sau apasă Gata."
        default: return session.face ? "Stânga, dreapta, sus, jos. Ce are plasă e scanat." : "Ce are plasă e deja scanat."
        }
    }

    private func round(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(.white).frame(width: 46, height: 46).background(Circle().fill(Color.ink)) }.accessibilityLabel(label)
    }

    private func trouble(_ t: ScanSession.Trouble) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "sensor.tag.radiowaves.forward").font(.system(size: 60, weight: .thin))
            switch t {
            case .noCamera:
                Text("Am nevoie de cameră").font(.title2.bold())
                Text("LiDAR-ul merge doar împreună cu accesul la cameră. Îl pornești din Configurări.").multilineTextAlignment(.center)
                Button("Deschide Configurări") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(MainButton())
            case .noSensor:
                Text("Lipsește senzorul").font(.title2.bold())
                Text("Pentru scanare trebuie un iPhone Pro, de la 12 Pro încoace.").multilineTextAlignment(.center)
            case .failed(let why):
                Text("Scanarea s-a oprit").font(.title2.bold())
                Text(why).multilineTextAlignment(.center)
            }
            Button("Înapoi") { done(nil) }.buttonStyle(SoftButton(fill: .white))
        }
        .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity).background(subject.color.ignoresSafeArea()).foregroundStyle(Color.ink)
    }

    private func start() {
        #if targetEnvironment(simulator)
        guard Demo.screen == "capture" || Demo.screen == "process" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { session.toggle() }
        if Demo.screen == "process" { DispatchQueue.main.asyncAfter(deadline: .now() + 14) { finish() } }
        #endif
    }

    private func finish() {
        step = 0
        Task {
            guard let r = await session.finish(step: { step = $0; progress = $1 }) else {
                problem = "Am prins prea puțin. Încearcă din nou, mai aproape și mai încet."
                return
            }
            let f = Date().formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "ro_RO")))
            let scan = Scan(title: "\(session.face ? "Față" : subject.name), \(f)", subject: subject, purpose: purpose, size: r.model.mesh.bounds.size, voxel: session.recipe.voxel, hasFloor: r.hasFloor)
            do { try await library.save(scan, model: r.model, sources: (r.photos, r.folder, r.frames, r.diary)); done(scan) } catch { problem = "Nu am putut salva modelul: \(error.localizedDescription)" }
        }
    }
}

private struct ProcessView: View {
    let subject: Subject
    let step: Int
    let mesh: Mesh?
    @State private var stage = ModelStage()
    private let names = ["Aliniez cadrele LiDAR", "Curăț forma", "Scot relieful fin", "Pun culorile"]
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if mesh == nil { ProgressView().controlSize(.large) } else { ModelCanvas(stage: stage, pitch: subject.pitch) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: step) { if let mesh { stage.show(mesh, look: [.points, .clay, .wire, .clay][min(step, 3)], inside: subject == .room) } }
            Panel(spacing: 18) {
                Text("Construiesc modelul").font(.title.bold())
                ProgressView(value: Double(step) + 0.5, total: Double(names.count)).tint(.ink)
                ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                    HStack(spacing: 12) {
                        Image(systemName: i < step ? "checkmark.circle.fill" : i == step ? "circle.inset.filled" : "circle").font(.title3)
                        Text(n).fontWeight(i == step ? .bold : .medium)
                    }
                    .foregroundStyle(i <= step ? Color.ink : Color(hex: 0x6A6C74))
                }
                Text("Durează un minut sau două. Totul se calculează pe telefon.").font(.footnote).foregroundStyle(Color.quiet)
            }
        }
        .foregroundStyle(Color.ink)
        .background(subject.color.ignoresSafeArea())
    }
}
