#if targetEnvironment(simulator)
import SwiftUI
import ScanCore

/// Opens any screen with a sample model in the simulator:
/// DEMO_MESHES is a folder with person.s3d and so on, DEMO_SUBJECT one of their names, DEMO_SCREEN a screen.
enum Demo {
    private static let env = ProcessInfo.processInfo.environment
    static let screen = env["DEMO_SCREEN"] ?? ""
    static let subject = Subject(rawValue: env["DEMO_SUBJECT"] ?? "") ?? .person
    private static var folder: URL? { env["DEMO_MESHES"].map { URL(fileURLWithPath: $0) } }

    @MainActor static func library() -> Library {
        guard let folder else { return Library() }
        let root = FileManager.default.temporaryDirectory.appending(path: "Demo")
        try? FileManager.default.removeItem(at: root)
        if screen != "empty" {
            for s in Subject.allCases {
                guard let d = try? Data(contentsOf: folder.appending(path: s.rawValue + ".s3d")), let m = Mesh(encoded: d) else { continue }
                if s == subject { ScanSession.demo = m }
                let titles = ["Casa Armenească", "Machetă cartier", "Andrei", "Sufragerie", "Ulcior"]
                let scan = Scan(title: titles[s.index], subject: s, purpose: env["DEMO_PURPOSE"].flatMap(Purpose.init) ?? .print, date: Date(timeIntervalSinceNow: Double(-s.index) * 90_000), size: m.bounds.size, voxel: Recipe(s, face: false).voxel, hasFloor: s != .room)
                let dir = root.appending(path: scan.id.uuidString)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? d.write(to: dir.appending(path: "mesh.s3d"))
                try? Snapshot.png(m, subject: s)?.write(to: dir.appending(path: "picture.png"))
                try? JSONEncoder().encode(scan).write(to: dir.appending(path: "scan.json"))
            }
        }
        return Library(root: root)
    }

    @MainActor static func path(_ l: Library) -> [Route] {
        switch screen {
        case "", "home", "empty": []
        case "pick": [.pick]
        case "purpose": [.purpose(subject)]
        case "prepare", "capture", "process": [.prepare(subject, .print)]
        default: l.scans.first { $0.subject == subject }.map { [.model($0)] } ?? []
        }
    }
}
#endif
