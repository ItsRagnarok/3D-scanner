import SwiftUI
import ScanCore

struct Scan: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var subject: Subject
    var purpose: Purpose
    var date = Date()
    /// Metres: width, height, depth.
    var size: SIMD3<Float>
    var voxel: Float
    /// The model stands on y = 0.
    var hasFloor: Bool

    var summary: String { subject == .room ? "\(Format.decimal(Double(size.x), 1)) × \(Format.decimal(Double(size.z), 1)) m" : Format.length(size.y) + " înălțime" }
}

/// Scans on this phone: one folder each, with the mesh, a picture and a small description. Nothing leaves the device.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var scans: [Scan] = []
    private let root: URL

    init(root: URL = URL.documentsDirectory.appending(path: "Scans")) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        scans = folders.compactMap { f in
            (try? Data(contentsOf: f.appending(path: "scan.json"))).flatMap { try? JSONDecoder().decode(Scan.self, from: $0) }
        }.sorted { $0.date > $1.date }
    }

    private func folder(_ s: Scan) -> URL { root.appending(path: s.id.uuidString) }

    func mesh(_ s: Scan) async -> Mesh? {
        let url = folder(s).appending(path: "mesh.s3d")
        return await Task.detached(priority: .userInitiated) { (try? Data(contentsOf: url)).flatMap(Mesh.init(encoded:)) }.value
    }

    func picture(_ s: Scan) -> UIImage? { UIImage(contentsOfFile: folder(s).appending(path: "picture.png").path) }

    /// Adds a scan, or replaces the one with the same id.
    func save(_ s: Scan, mesh: Mesh?) async throws {
        let dir = folder(s)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let mesh {
            let subject = s.subject
            try await Task.detached(priority: .userInitiated) {
                try mesh.encoded().write(to: dir.appending(path: "mesh.s3d"), options: .atomic)
                try Snapshot.png(mesh, subject: subject)?.write(to: dir.appending(path: "picture.png"), options: .atomic)
            }.value
        }
        try JSONEncoder().encode(s).write(to: dir.appending(path: "scan.json"), options: .atomic)
        if let i = scans.firstIndex(where: { $0.id == s.id }) { scans[i] = s } else { scans.insert(s, at: 0) }
    }

    func delete(_ s: Scan) {
        try? FileManager.default.removeItem(at: folder(s))
        scans.removeAll { $0.id == s.id }
    }
}
