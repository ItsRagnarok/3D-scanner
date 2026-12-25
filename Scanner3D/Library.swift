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

    func model(_ s: Scan) async -> Model? {
        let dir = folder(s)
        return await Task.detached(priority: .userInitiated) {
            guard let mesh = (try? Data(contentsOf: dir.appending(path: "mesh.s3d"))).flatMap(Mesh.init(encoded:)) else { return nil }
            var m = Model(mesh: mesh)
            if let uv = try? Data(contentsOf: dir.appending(path: "skin.uv")), uv.count == mesh.indices.count * 8, let jpeg = try? Data(contentsOf: dir.appending(path: "skin.jpg")) {
                m.uv = [SIMD2<Float>](unsafeUninitializedCapacity: mesh.indices.count) { out, n in _ = uv.copyBytes(to: UnsafeMutableRawBufferPointer(out)); n = mesh.indices.count }
                m.picture = jpeg
            }
            return m
        }.value
    }

    /// The photos of a scan, for painting it again.
    func album(_ s: Scan) -> Album { Album(folder: folder(s).appending(path: "photos"), slack: max(0.006, s.voxel)) }

    func hasSources(_ s: Scan) -> Bool { FileManager.default.fileExists(atPath: folder(s).appending(path: "frames.bin").path) }

    /// What the sensors gave, small enough to send: depth packed tight, photos at a third of their size, and the diary of the scan.
    func raw(_ s: Scan) async throws -> URL {
        let dir = folder(s), album = album(s), to = FileManager.default.temporaryDirectory.appending(path: Files.safe(s.title) + "-brut.zip")
        return try await Task.detached(priority: .userInitiated) {
            var files = ["scan.json", "diary.json", "frames.bin", "mesh.s3d"].compactMap { n in (try? Data(contentsOf: dir.appending(path: n))).map { (n, $0) } }
            files = files.map { n, d in n.hasSuffix(".json") ? (n, d) : (try? (d as NSData).compressed(using: .zlib) as Data).map { (n + ".z", $0) } ?? (n, d) }
            if let d = try? Data(contentsOf: album.folder.appending(path: "photos.json")) { files.append(("photos/photos.json", d)) }
            for p in album.photos {
                autoreleasepool {
                    let url = album.folder.appending(path: p.file)
                    if let small = Studio.small(url, width: 1280) { files.append(("photos/" + p.file, small)) }
                }
            }
            try Export.bundle(files).write(to: to, options: .atomic)
            return to
        }.value
    }

    func picture(_ s: Scan) -> UIImage? { UIImage(contentsOfFile: folder(s).appending(path: "picture.png").path) }

    /// Adds a scan, or replaces the one with the same id.
    func save(_ s: Scan, model: Model? = nil, sources: (photos: [KeptPhoto], folder: URL, frames: Data, diary: Data)? = nil) async throws {
        let dir = folder(s), subject = s.subject
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if let model {
                try model.mesh.encoded().write(to: dir.appending(path: "mesh.s3d"), options: .atomic)
                let uv = dir.appending(path: "skin.uv"), jpg = dir.appending(path: "skin.jpg")
                if model.isPainted {
                    try model.uv.withUnsafeBytes { Data($0) }.write(to: uv, options: .atomic)
                    try model.picture!.write(to: jpg, options: .atomic)
                } else { try? fm.removeItem(at: uv); try? fm.removeItem(at: jpg) }
                try Snapshot.png(model, subject: subject)?.write(to: dir.appending(path: "picture.png"), options: .atomic)
            }
            if let sources {
                let to = dir.appending(path: "photos")
                try? fm.removeItem(at: to)
                try fm.moveItem(at: sources.folder, to: to)
                try JSONEncoder().encode(sources.photos).write(to: to.appending(path: "photos.json"))
                try sources.frames.write(to: dir.appending(path: "frames.bin"))
                try sources.diary.write(to: dir.appending(path: "diary.json"))
            }
        }.value
        try JSONEncoder().encode(s).write(to: dir.appending(path: "scan.json"), options: .atomic)
        if let i = scans.firstIndex(where: { $0.id == s.id }) { scans[i] = s } else { scans.insert(s, at: 0) }
    }

    func delete(_ s: Scan) {
        try? FileManager.default.removeItem(at: folder(s))
        scans.removeAll { $0.id == s.id }
    }
}

/// The photos that belong to a scan.
struct Album {
    let folder: URL
    let slack: Float
    var photos: [KeptPhoto] { (try? Data(contentsOf: folder.appending(path: "photos.json"))).flatMap { try? JSONDecoder().decode([KeptPhoto].self, from: $0) } ?? [] }

    /// Paints a changed mesh again; without photos it keeps its vertex colours.
    func paint(_ m: Mesh, side: Int = 4096) -> Model { Studio.paint(m, photos, folder: folder, slack: slack, side: side) ?? Model(mesh: m) }
}
