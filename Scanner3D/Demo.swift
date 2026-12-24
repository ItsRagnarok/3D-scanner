#if targetEnvironment(simulator)
import SwiftUI
import ScanCore

/// Opens any screen with a sample model in the simulator:
/// DEMO_SCREEN is a screen, DEMO_SUBJECT the name of a sample. DEMO_SCREEN=files writes one file of each kind to DEMO_OUT.
enum Demo {
    private static let env = ProcessInfo.processInfo.environment
    static let screen = env["DEMO_SCREEN"] ?? ""
    /// How much farther than right the phone stands: 1 is perfect.
    static let distance = Float(env["DEMO_DISTANCE"] ?? "") ?? 1
    static let subject = Subject(rawValue: env["DEMO_SUBJECT"] ?? "") ?? .person
    private static var on: Bool { env["DEMO_SCREEN"] != nil }

    @MainActor static func library() -> Library {
        guard on else { return Library() }
        if screen == "files" { files() }
        let root = FileManager.default.temporaryDirectory.appending(path: "Demo")
        try? FileManager.default.removeItem(at: root)
        if screen != "empty" {
            for s in Subject.allCases {
                guard let m = Samples.mesh(s) else { continue }
                if s == subject { ScanSession.demo = m }
                let titles = ["Casa Armenească", "Machetă cartier", "Andrei", "Sufragerie", "Ulcior"]
                let scan = Scan(title: titles[s.index], subject: s, purpose: env["DEMO_PURPOSE"].flatMap(Purpose.init) ?? .print, date: Date(timeIntervalSinceNow: Double(-s.index) * 90_000), size: m.bounds.size, voxel: Recipe(s, face: false).voxel, hasFloor: s != .room)
                let dir = root.appending(path: scan.id.uuidString)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? m.encoded().write(to: dir.appending(path: "mesh.s3d"))
                try? Snapshot.png(m, subject: s)?.write(to: dir.appending(path: "picture.png"))
                try? JSONEncoder().encode(scan).write(to: dir.appending(path: "scan.json"))
            }
        }
        return Library(root: root)
    }

    private static func files() {
        guard let m = Samples.mesh(subject), let out = env["DEMO_OUT"] else { return }
        let s = Scan(title: "Probă șțâ", subject: subject, purpose: .print, size: m.bounds.size, voxel: Recipe(subject, face: false).voxel, hasFloor: true)
        for k in [FileKind.stl, .threeMF, .obj, .dxf, .pdf, .points, .usdz, .glb] {
            do {
                let u = try Files.make(k, m, scan: s, triangles: 20_000, cuts: [:]), to = URL(fileURLWithPath: out).appending(path: "\(subject.rawValue)-\(k.rawValue).\(k.ext)")
                try? FileManager.default.removeItem(at: to)
                try FileManager.default.copyItem(at: u, to: to)
            } catch { try? Data("\(k): \(error)".utf8).write(to: URL(fileURLWithPath: out).appending(path: "\(k)-ERROR.txt")) }
        }
    }

    @MainActor static func path(_ l: Library) -> [Route] {
        switch screen {
        case "", "home", "empty", "files": []
        case "pick": [.pick]
        case "purpose": [.purpose(subject)]
        case "prepare", "capture", "process": [.prepare(subject, .print)]
        default: l.scans.first { $0.subject == subject }.map { [.model($0)] } ?? []
        }
    }
}
#endif
