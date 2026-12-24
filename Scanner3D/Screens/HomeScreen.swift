import SwiftUI

struct HomeScreen: View {
    @EnvironmentObject private var library: Library
    @Binding var path: [Route]
    @State private var doomed: Scan?

    var body: some View {
        ScrollView {
            if library.scans.isEmpty { empty } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                    ForEach(library.scans) { s in
                        Button { path.append(.model(s)) } label: { Tile(scan: s, picture: library.picture(s)) }
                            .buttonStyle(.plain)
                            .contextMenu { Button("Șterge", systemImage: "trash", role: .destructive) { doomed = s } }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .background(.white)
        .navigationTitle("Scanările tale")
        .safeAreaInset(edge: .bottom) {
            Button { path.append(.pick) } label: { Label("Scanează", systemImage: "cube.transparent") }
                .buttonStyle(MainButton()).padding(.horizontal, 16).padding(.bottom, 8)
        }
        .confirmationDialog("Ștergi „\(doomed?.title ?? "")”? Nu se mai poate recupera.", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } }), titleVisibility: .visible) {
            Button("Șterge scanarea", role: .destructive) { if let d = doomed { library.delete(d) } }
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(Subject.allCases) { s in
                    Image(systemName: s.icon).font(.title2).frame(width: 60, height: 76).background(RoundedRectangle(cornerRadius: 18).fill(s.color))
                }
            }
            .accessibilityHidden(true)
            Text("Încă nu ai scanat nimic").font(.title2.bold()).padding(.top, 14)
            Text("Alege ce vrei să scanezi, mergi în jurul lui și primești modelul 3D aici.").foregroundStyle(Color.quiet).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28).padding(.top, 120)
    }

    private struct Tile: View {
        let scan: Scan
        let picture: UIImage?
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 124).overlay { if let picture { Image(uiImage: picture).resizable().scaledToFit() } }
                Text(scan.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(scan.summary).font(.footnote)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 26).fill(scan.subject.color))
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 26))
        }
    }
}
