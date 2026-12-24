import XCTest
@testable import ScanCore

final class GuideTests: XCTestCase {
    let object = Reach(0.18, 0.3, 0.5, 0.9)

    func settle(_ g: inout DistanceGuide, _ d: Float) -> DistanceGuide.Reading { for _ in 0..<30 { _ = g.update(d, dt: 0.08) }; return g.reading! }

    func testZones() {
        var g = DistanceGuide(object)
        XCTAssertEqual(settle(&g, 0.4).zone, .perfect)
        let near = settle(&g, 0.21)
        XCTAssertEqual(near.zone, .near); XCTAssertEqual(near.move, 0.09, accuracy: 0.002); XCTAssertEqual(near.strength, 0.75, accuracy: 0.02)
        let far = settle(&g, 0.8)
        XCTAssertEqual(far.zone, .far); XCTAssertEqual(far.move, 0.3, accuracy: 0.002)
        XCTAssertEqual(settle(&g, 0.18).place, 0, accuracy: 0.01)
        XCTAssertNil(g.update(nil, dt: 0.08))
    }

    func testBorderDoesNotFlicker() {
        var g = DistanceGuide(object), changes = 0, zone = settle(&g, 0.35).zone
        for i in 0..<200 { let r = g.update(0.3 + (i % 2 == 0 ? 0.008 : -0.008), dt: 0.08)!; if r.zone != zone { changes += 1; zone = r.zone } }
        XCTAssertLessThanOrEqual(changes, 1)
    }

    func beats(_ d: Float, seconds: Double, tooFast: Bool = false, from: Float = 0.4) -> [Pulse.Beat] {
        var g = DistanceGuide(object), p = Pulse(), out: [Pulse.Beat] = [], t = 0.0
        for _ in 0..<12 { t += 0.08; _ = p.next(g.update(from, dt: 0.08), tooFast: false, at: t) }
        let end = t + seconds
        while t < end { t += 0.08; if let b = p.next(g.update(d, dt: 0.08), tooFast: tooFast, at: t) { out.append(b) } }
        return out
    }

    func testVibrations() {
        XCTAssertTrue(beats(0.4, seconds: 10).isEmpty, "silence while all is well")
        XCTAssertEqual(beats(0.4, seconds: 5, from: 0.8), [.arrived])
        let slight = beats(0.27, seconds: 6).count, close = beats(0.18, seconds: 6).count, far = beats(0.85, seconds: 6).count
        XCTAssertGreaterThan(close, slight * 3 / 2)
        XCTAssertGreaterThan(close, far * 2)
        XCTAssertGreaterThan(far, 4)
        XCTAssertEqual(Set(beats(0.4, seconds: 5, tooFast: true).map { "\($0)" }), ["tooFast"])
        XCTAssertTrue(beats(0.27, seconds: 0.4).isEmpty, "a short slip is forgiven")
    }

    func testDistanceIgnoresTheBackground() throws {
        var seed = SplitMix(s: 2)
        let f = Scene.figure().frame(.looking(from: Vec3(0.75, 1.3, 1.4), to: Vec3(0.5, 0.9, 0)), seed: &seed)
        let d = try XCTUnwrap(f.subjectDistance(in: Region(center: .zero, radius: 0.6, bottom: 0.03, top: 2)))
        XCTAssertEqual(d, 1.45, accuracy: 0.2)
    }

    func testNoticesWhatIsCutOff() throws {
        var seed = SplitMix(s: 4)
        let r = Region(center: .zero, radius: 0.6, bottom: -0.03, top: 2.2)
        func look(_ y: Float, from d: Float) throws -> (Bool, Bool) {
            let f = Scene.figure().frame(.looking(from: Vec3(0, y, d), to: Vec3(0, y, 0)), seed: &seed), k = try XCTUnwrap(f.fits(r))
            return (k.above, k.below)
        }
        XCTAssertTrue(try look(0.85, from: 2.4) == (true, true), "all of it")
        XCTAssertTrue(try look(1.4, from: 1.1) == (true, false), "head but no feet")
        XCTAssertTrue(try look(0.4, from: 1.1) == (false, true), "feet but no head")
        XCTAssertTrue(try look(0.9, from: 0.8) == (false, false), "neither")
        XCTAssertNil(Scene.figure().frame(.looking(from: Vec3(0, 1, 1.5), to: Vec3(0, 1, 5)), seed: &seed).fits(r))
    }
}
