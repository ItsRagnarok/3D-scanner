import UIKit
import ScanCore

/// A short record of a scan: no pictures, no names, only how it went.
struct Diary: Codable {
    struct Moment: Codable { var t: Double; var distance: Float?; var zone: String; var hint: String }

    private(set) var moments: [Moment] = []
    private var device = "", system = "", app = "", subject = ""
    private var fused = 0, lost = 0, jumps = 0, photos = 0, triangles = 0
    private var stages: [Double] = []
    private var start: Double?

    /// Keeps about three moments a second.
    mutating func note(at time: Double, distance: Float?, zone: DistanceGuide.Zone?, hint: ScanSession.Hint) {
        let t = time - (start ?? time)
        if start == nil { start = time }
        guard t - (moments.last?.t ?? -1) > 0.3, moments.count < 3000 else { return }
        moments.append(Moment(t: (t * 10).rounded() / 10, distance: distance.map { ($0 * 100).rounded() / 100 }, zone: zone.map { "\($0)" } ?? "none", hint: "\(hint)"))
    }

    mutating func finish(subject: String, fused: Int, lost: Int, jumps: Int, photos: Int, triangles: Int, stages: [Double]) {
        var info = utsname()
        uname(&info)
        device = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        system = ProcessInfo.processInfo.operatingSystemVersionString
        app = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        self.subject = subject; self.fused = fused; self.lost = lost; self.jumps = jumps; self.photos = photos; self.triangles = triangles
        self.stages = stages.map { ($0 * 10).rounded() / 10 }
    }

    func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
}
