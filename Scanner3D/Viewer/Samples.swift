import SwiftUI
import ScanCore

/// The five drawn models that show each kind of subject before there is a scan.
enum Samples {
    private static var meshes: [Subject: Mesh] = [:]
    private static let lock = NSLock()

    static func mesh(_ s: Subject) -> Mesh? {
        lock.lock(); defer { lock.unlock() }
        if let m = meshes[s] { return m }
        let m = Bundle.main.url(forResource: s.rawValue, withExtension: "s3d").flatMap { try? Data(contentsOf: $0) }.flatMap(Mesh.init(encoded:))
        meshes[s] = m
        return m
    }

    @MainActor private static var pictures: [Subject: UIImage] = [:]
    @MainActor static func picture(_ s: Subject) async -> UIImage? {
        if let p = pictures[s] { return p }
        let p = await Task.detached(priority: .userInitiated) { mesh(s).flatMap { Snapshot.png($0, subject: s, look: s == .room ? .color : .clay, square: true) }.flatMap(UIImage.init(data:)) }.value
        pictures[s] = p
        return p
    }
}

struct SampleView: View {
    let subject: Subject
    @State private var stage = ModelStage()
    var body: some View {
        ModelCanvas(stage: stage, yaw: 0.5, pitch: subject.pitch)
            .onChange(of: subject, initial: true) { if let m = Samples.mesh(subject) { stage.show(m, look: subject == .room ? .color : .clay, inside: subject == .room) } }
    }
}

struct SampleThumb: View {
    let subject: Subject
    @State private var picture: UIImage?
    var body: some View {
        Color.clear.overlay { if let picture { Image(uiImage: picture).resizable().scaledToFit().padding(3) } }
            .task { picture = await Samples.picture(subject) }
            .accessibilityHidden(true)
    }
}
