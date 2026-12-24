import ARKit
import AVFoundation
import SceneKit
import SwiftUI
import ScanCore

struct PickScreen: View {
    @Binding var path: [Route]
    @State private var subject = Subject.person

    var body: some View {
        VStack(spacing: 0) {
            SampleView(subject: subject)
            Panel(spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(subject.name).font(.title2.bold())
                    Text(subject.what).foregroundStyle(Color.quiet)
                }
                HStack(spacing: 8) {
                    ForEach(Subject.allCases) { s in
                        Button { withAnimation(.snappy) { subject = s } } label: {
                            VStack(spacing: 6) {
                                SampleThumb(subject: s).frame(maxWidth: .infinity, minHeight: 68, maxHeight: 68)
                                    .background(RoundedRectangle(cornerRadius: 20).fill(s.color))
                                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.ink, lineWidth: s == subject ? 3 : 0))
                                Text(s.name).font(.footnote.weight(s == subject ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.8)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(s == subject ? .isSelected : [])
                    }
                }
                HStack(spacing: 8) { fact("Distanță", subject.range); fact("Cum scanează", subject.how) }
                Button("Continuă") { path.append(.purpose(subject)) }.buttonStyle(MainButton())
            }
        }
        .background(subject.color.ignoresSafeArea())
        .navigationTitle("Ce scanezi?").navigationBarTitleDisplayMode(.inline)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(name).font(.footnote).foregroundStyle(Color.quiet)
            Text(value).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.field))
    }
}

struct PurposeScreen: View {
    let subject: Subject
    @Binding var path: [Route]
    @State private var purpose = Purpose.print

    var body: some View {
        VStack(spacing: 0) {
            SampleView(subject: subject)
            Panel {
                Text("Pentru ce îl vrei?").font(.title.bold())
                VStack(spacing: 8) {
                    ForEach(Purpose.allCases) { p in
                        Button { purpose = p } label: {
                            HStack(spacing: 14) {
                                Image(systemName: p.icon).font(.title3).frame(width: 46, height: 46).background(RoundedRectangle(cornerRadius: 15).fill(.white))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(p.name).font(.body.weight(.semibold))
                                    Text(p.what).font(.footnote)
                                    Text(p.formats.map(\.label).joined(separator: ", ")).font(.footnote.weight(.semibold))
                                }
                                Spacer(minLength: 0)
                                Dot(on: p == purpose)
                            }
                            .padding(12).background(RoundedRectangle(cornerRadius: 22).fill(p == purpose ? subject.color : Color.field))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(p == purpose ? .isSelected : [])
                    }
                }
                Button("Continuă") { path.append(.prepare(subject, purpose)) }.buttonStyle(MainButton())
            }
        }
        .background(subject.color.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PrepareScreen: View {
    let subject: Subject
    let purpose: Purpose
    @Binding var path: [Route]
    @State private var face = false
    @State private var consent = false
    @State private var scanning = false

    private var supported: Bool { ScanSession.isSupported(face: face) }

    var body: some View {
        VStack(spacing: 0) {
            Orbit(subject: subject, face: face).accessibilityHidden(true)
            Panel {
                Text(face ? "Întoarce capul încet" : subject.prepTitle).font(.title.bold())
                HStack {
                    VStack(alignment: .leading) { Text("Distanța perfectă").fontWeight(.semibold); Text("Vibrează când ieși din ea").font(.footnote) }
                    Spacer()
                    Text(subject.reach(face: face).text).font(.title3.bold())
                }
                .padding(.horizontal, 16).padding(.vertical, 11).background(RoundedRectangle(cornerRadius: 20).fill(subject.color))
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(face ? Subject.faceTips : subject.tips, id: \.self) { t in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "checkmark").font(.caption.bold()).frame(width: 26, height: 26).background(Circle().fill(subject.color))
                            Text(t).font(.callout).padding(.top, 2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if subject == .person {
                    Choice(options: [(false, "Corp, cu LiDAR"), (true, "Fața, cu TrueDepth")], value: $face)
                    Toggle(isOn: $consent) { Text("Persoana e de acord să fie scanată").font(.callout) }.tint(.ink)
                }
                if !supported {
                    Label(face ? "Telefonul ăsta nu are senzor TrueDepth." : "Telefonul ăsta nu are LiDAR. Îl au iPhone-urile Pro, de la 12 Pro încoace.", systemImage: "exclamationmark.triangle.fill").font(.callout)
                }
                Button("Începe scanarea") { scanning = true }.buttonStyle(MainButton()).disabled(!supported || (subject == .person && !consent))
            }
        }
        .background(subject.color.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $scanning) {
            CaptureScreen(subject: subject, purpose: purpose, face: face) { scan in
                scanning = false
                if let scan { path = [.model(scan)] }
            }
        }
        #if targetEnvironment(simulator)
        .onAppear { if Demo.screen == "capture" || Demo.screen == "process" { scanning = true } }
        #endif
    }
}

/// The sample model with the path to walk around it.
private struct Orbit: View {
    let subject: Subject
    let face: Bool
    @State private var stage = ModelStage()

    var body: some View {
        ModelCanvas(stage: stage, yaw: 0.5, pitch: subject == .room ? 0.7 : 0.32, fill: subject == .room ? 0.86 : 0.66)
            .allowsHitTesting(false)
            .onChange(of: face, initial: true) { draw() }
    }

    private func draw() {
        guard var m = Samples.mesh(subject) else { return }
        if face { m = m.cut(.y, at: 1.42, keepAbove: true) }
        stage.show(m, look: subject == .room ? .color : .clay, inside: subject == .room, ground: !face)
        guard !face else { stage.decorate([]); return }
        let b = m.bounds, c = b.center, ink = Color.ink, room = subject == .room
        let r = room ? 1.3 : length(Vec3(b.size.x, 0, b.size.z)) * (subject == .person ? 0.95 : 0.72)
        let levels: [Float] = room ? [1.4] : subject == .building ? [b.size.y * 0.12] : [b.size.y * 0.2, b.size.y * 0.95]
        var nodes: [SCNNode] = []
        for (i, y) in levels.enumerated() {
            let dots = (0..<72).map { k -> Vec3 in let a = Float(k) / 72 * 2 * .pi; return Vec3(c.x + sin(a) * r, y, c.z + cos(a) * r) }
            nodes.append(SCNNode(geometry: .points(dots, colors: dots.map { _ in linear(SIMD3(23, 24, 28)) }, size: 9)))
            // The phone, facing the subject.
            let a: Float = i == 0 ? -0.35 : 1.5, h = length(b.size) * 0.12, phone = SCNNode(geometry: SCNBox(width: CGFloat(h * 0.5), height: CGFloat(h), length: CGFloat(h * 0.07), chamferRadius: CGFloat(h * 0.03)))
            phone.geometry!.firstMaterial = .flat(UIColor(ink))
            let glass = SCNNode(geometry: SCNBox(width: CGFloat(h * 0.43), height: CGFloat(h * 0.92), length: CGFloat(h * 0.075), chamferRadius: CGFloat(h * 0.02)))
            glass.geometry!.firstMaterial = .flat(.white)
            phone.addChildNode(glass)
            phone.simdPosition = Vec3(c.x + sin(a) * r, y, c.z + cos(a) * r)
            phone.eulerAngles.y = a
            nodes.append(phone)
        }
        stage.decorate(nodes)
    }
}
