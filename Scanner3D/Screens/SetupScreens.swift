import ARKit
import AVFoundation
import SwiftUI

struct PickScreen: View {
    @Binding var path: [Route]
    @State private var subject = Subject.person

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Image(systemName: subject.icon).font(.system(size: 170, weight: .thin)).foregroundStyle(Color.ink).contentTransition(.symbolEffect(.replace)).accessibilityHidden(true)
            Spacer(minLength: 0)
            Panel(spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(subject.name).font(.title2.bold())
                    Text(subject.what).foregroundStyle(Color.quiet)
                }
                HStack(spacing: 8) {
                    ForEach(Subject.allCases) { s in
                        Button { withAnimation(.snappy) { subject = s } } label: {
                            VStack(spacing: 6) {
                                Image(systemName: s.icon).font(.title2).frame(maxWidth: .infinity, minHeight: 68)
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
            Spacer(minLength: 0)
            Image(systemName: subject.icon).font(.system(size: 90, weight: .thin)).foregroundStyle(Color.ink).accessibilityHidden(true)
            Spacer(minLength: 0)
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
            Spacer(minLength: 0)
            Orbit(icon: face ? "face.smiling" : subject.icon, rings: subject == .building || subject == .room || face ? 1 : 2).frame(maxHeight: 260).accessibilityHidden(true)
            Spacer(minLength: 0)
            Panel {
                Text(face ? "Întoarce capul încet" : subject.prepTitle).font(.title.bold())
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

/// The path to walk, drawn around the subject.
private struct Orbit: View {
    let icon: String
    let rings: Int
    var body: some View {
        ZStack {
            ForEach(0..<rings, id: \.self) { i in ring(i).trim(from: 0.5, to: 1).stroke(style: dash).frame(width: 290, height: 84).offset(y: y(i)) }
            Image(systemName: icon).font(.system(size: 130, weight: .thin))
            ForEach(0..<rings, id: \.self) { i in
                ring(i).trim(from: 0, to: 0.5).stroke(style: dash).frame(width: 290, height: 84).offset(y: y(i))
                Image(systemName: "iphone.gen3").font(.system(size: 34)).padding(3).background(RoundedRectangle(cornerRadius: 9).fill(.white).padding(.horizontal, 4))
                    .offset(x: i == 0 ? -88 : 104, y: y(i) + (i == 0 ? 33 : 29))
            }
        }
        .foregroundStyle(Color.ink)
    }
    private func ring(_ i: Int) -> Ellipse { Ellipse() }
    private func y(_ i: Int) -> CGFloat { rings == 1 ? 40 : i == 0 ? 60 : -66 }
    private var dash: StrokeStyle { StrokeStyle(lineWidth: 3, lineCap: .round, dash: [1, 9]) }
}
