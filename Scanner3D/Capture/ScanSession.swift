import ARKit
import os
import SwiftUI
import ScanCore

/// Runs one scan: reads depth from ARKit, fuses it on a queue of its own and reports progress to the screen.
final class ScanSession: NSObject, ObservableObject, ARSessionDelegate, @unchecked Sendable {
    enum Phase { case aiming, scanning, paused }
    enum Trouble: Equatable { case noCamera, noSensor, failed(String) }
    enum Hint { case aim, go, floor, slower, closer, farther, lost, faceLost, full, nearly, done }

    struct Result { var mesh: Mesh; var hasFloor: Bool }

    static let sectors = 36

    @Published private(set) var phase = Phase.aiming
    @Published private(set) var covered = [Bool](repeating: false, count: sectors)
    /// Where the phone is on the coverage ring, in radians.
    @Published private(set) var heading: Float = 0
    @Published private(set) var distance: Float?
    /// Square metres scanned so far.
    @Published private(set) var area = 0.0
    @Published private(set) var hint = Hint.aim
    @Published private(set) var trouble: Trouble?

    let subject: Subject
    let face: Bool
    let recipe: Recipe
    let stage: LiveStage
    let ar = ARSession()

    private let frames = DispatchQueue(label: "scan.frames", qos: .userInteractive)
    private let work = DispatchQueue(label: "scan.fusion", qos: .userInitiated)
    private let busy = OSAllocatedUnfairLock(initialState: false)
    private var lastTime = 0.0 // frames queue

    // Only touched on `work`.
    private var volume: Volume
    private var tracker = Tracker()
    private var running = false
    private var region: Region?
    private var ground: Float?
    private var lastPose: (Pose, Double)?
    private var waiting = Set<BlockKey>()
    private var areas: [BlockKey: Double] = [:]
    private var drawn: [BlockKey: Int] = [:]
    private var fused = 0

    static func isSupported(face: Bool) -> Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return face ? ARFaceTrackingConfiguration.isSupported : ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
        #endif
    }

    init(subject: Subject, face: Bool) {
        self.subject = subject; self.face = face
        recipe = Recipe(subject, face: face)
        volume = Volume(voxel: recipe.voxel)
        stage = LiveStage(tint: UIColor(subject.color))
        super.init()
        ar.delegateQueue = frames
        ar.delegate = self
    }

    // MARK: Control, from the main thread

    @MainActor func open() {
        guard Self.isSupported(face: face) else { trouble = .noSensor; return }
        #if targetEnvironment(simulator)
        replay()
        #else
        if face {
            let c = ARFaceTrackingConfiguration()
            c.maximumNumberOfTrackedFaces = 1
            ar.run(c, options: [.resetTracking, .removeExistingAnchors])
        } else {
            let c = ARWorldTrackingConfiguration()
            c.frameSemantics = .sceneDepth
            c.environmentTexturing = .none
            ar.run(c, options: [.resetTracking, .removeExistingAnchors])
        }
        #endif
        UIApplication.shared.isIdleTimerDisabled = true
    }

    @MainActor func close() {
        ar.pause()
        work.async { self.running = false }
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func toggle() {
        phase = phase == .scanning ? .paused : .scanning
        let on = phase == .scanning
        work.async { self.running = on; self.lastPose = nil }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Share of what has to be seen, 0...1; nil where there is no natural end (a building).
    var progress: Double? {
        guard subject != .building else { return nil }
        if face { return Double(Self.faceSectors.filter { covered[$0] }.count) / Double(Self.faceSectors.count) }
        return Double(covered.filter { $0 }.count) / Double(Self.sectors)
    }

    var canFinish: Bool { if let progress { progress > 0.2 } else { area > 1 } }

    private static let faceSectors = (-5...4).map { ($0 + sectors) % sectors }

    // MARK: ARKit

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // About twelve frames a second is all the fusion needs; the rest are skipped, never queued.
        guard frame.timestamp - lastTime > 0.075, busy.withLock({ b in if b { return false }; b = true; return true }) else { return }
        lastTime = frame.timestamp
        let lost: Bool
        if case .normal = frame.camera.trackingState { lost = false } else { lost = true }
        var depth: DepthFrame?, toWorld = matrix_identity_float4x4
        if face { if let (d, m) = DepthReader.face(frame) { depth = d; toWorld = m } } else { depth = DepthReader.lidar(frame) }
        let time = frame.timestamp
        work.async {
            self.take(depth, toWorld: toWorld, lost: lost && !self.face, time: time)
            self.busy.withLock { $0 = false }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        let t: Trouble = (error as? ARError)?.code == .cameraUnauthorized ? .noCamera : .failed(error.localizedDescription)
        DispatchQueue.main.async { self.trouble = t }
    }

    func sessionWasInterrupted(_ session: ARSession) {
        work.async { self.running = false }
        DispatchQueue.main.async { if self.phase == .scanning { self.phase = .paused } }
    }

    // MARK: Fusion, on `work`

    private func take(_ frame: DepthFrame?, toWorld: simd_float4x4, lost: Bool, time: Double) {
        guard var f = frame, !lost else {
            let h: Hint = face ? .faceLost : .lost
            DispatchQueue.main.async { self.hint = h; self.distance = nil }
            return
        }
        let raw = f
        f.clean(minConfidence: recipe.confidence, range: recipe.range)
        let middle = raw.centerDistance
        var next: Hint = running ? .go : .aim, pose = f.pose

        // While aiming, remember where the floor is: it may be out of sight when the scan starts.
        if region == nil, recipe.reach != nil, !face, let middle, let g = f.ground(near: f.pose.apply(Vec3(0, 0, -middle)), within: 2) { ground = g }
        if running {
            var tooFast = false
            if let (p, t) = lastPose {
                let dt = Float(max(0.01, time - t)), move = length(pose.t - p.t) / dt, turn = (pose * p.inverse).rotationAngle / dt
                tooFast = move > (recipe.reach == nil ? 1.8 : 1.2) || turn > 1.6
            }
            lastPose = (pose, time)
            if volume.isFull { next = .full }
            else if tooFast { next = .slower }
            else if prepare(f, middle: middle) {
                if recipe.refines { pose = tracker.track(f, in: volume); f.pose = pose }
                volume.integrate(f)
                fused += 1
                waiting.formUnion(volume.takeChanges())
                if fused % 3 == 0 { refresh() }
            } else if middle != nil { next = .floor }
        }
        if next == .go || next == .aim, let middle, recipe.reach != nil {
            if middle > recipe.range.upperBound * 0.85 { next = .closer } else if middle < recipe.range.lowerBound * 1.1 { next = .farther }
        }
        report(pose, middle: middle, hint: next)
        stage.show(points: raw, toWorld: Pose(toWorld), correction: tracker.correction, range: recipe.range)
    }

    /// Fixes the space around the subject from the first frame that shows it.
    private func prepare(_ f: DepthFrame, middle: Float?) -> Bool {
        if region != nil || recipe.reach == nil {
            if ground == nil, recipe.reach == nil, let middle { ground = f.ground(near: f.pose.apply(Vec3(0, 0, -middle)), within: 3) }
            return true
        }
        guard let reach = recipe.reach else { return true }
        if face {
            // Face coordinates: the origin is inside the head, y up.
            region = Region(center: Vec3(0, 0, -0.04), radius: reach.radius, bottom: -0.2, top: reach.height - 0.2)
        } else {
            guard let middle else { return false }
            let hit = f.pose.apply(Vec3(0, 0, -middle))
            var ahead = hit - f.pose.t
            ahead.y = 0
            let center = hit + normalize(ahead) * recipe.depth
            guard let g = f.ground(near: center, within: reach.radius * 1.6) ?? ground else { return false }
            ground = g
            region = Region(center: Vec3(center.x, g, center.z), radius: reach.radius, bottom: g - recipe.voxel * 3, top: g + reach.height)
        }
        volume.region = region
        return true
    }

    private func refresh() {
        // Pieces never drawn come first, then the ones drawn longest ago, so that none is left waiting.
        let now = Array(waiting.sorted { (drawn[$0] ?? -1) < (drawn[$1] ?? -1) }.prefix(32))
        for k in now { drawn[k] = fused }
        waiting.subtract(now)
        var parts: [(BlockKey, Mesh)] = []
        for k in now {
            let m = volume.surface(chunk: k, minWeight: 0.6)
            areas[k] = m.area
            parts.append((k, m))
        }
        stage.show(parts)
    }

    private func report(_ pose: Pose, middle: Float?, hint: Hint) {
        let back = pose.z // points from the scene to the phone
        let angle: Float
        if subject == .room { angle = atan2(-back.x, -back.z) }
        else if let c = region?.center { angle = atan2(pose.t.x - c.x, pose.t.z - c.z) }
        else { angle = atan2(back.x, back.z) }
        let mark = running && (region != nil || recipe.reach == nil) && hint != .slower && hint != .full, total = areas.values.reduce(0, +)
        DispatchQueue.main.async {
            self.heading = angle
            self.distance = middle
            self.area = total
            if mark {
                let mid = Int((angle / (2 * .pi) * Float(Self.sectors)).rounded(.down)), wide = self.subject == .room ? 2 : 1
                for i in -wide...wide { self.covered[((mid + i) % Self.sectors + Self.sectors) % Self.sectors] = true }
            }
            var h = hint
            if h == .go, let p = self.progress { if p >= 0.995 { h = .done } else if p > 0.75 { h = .nearly } }
            if self.phase != .aiming || h != .go { self.hint = h }
        }
    }

    // MARK: End

    /// Stops the camera and builds the final mesh. `step` runs on the main thread with the number of the stage that starts and the mesh so far.
    func finish(step: @escaping (Int, Mesh?) -> Void) async -> Result? {
        await close()
        return await withCheckedContinuation { done in
            work.async {
                func say(_ n: Int, _ m: Mesh?) { DispatchQueue.main.async { step(n, m) } }
                say(0, nil)
                let v = self.volume, voxel = self.recipe.voxel
                // Keep only what several frames agree on; with few frames, be content with less.
                var m = v.surface(minWeight: v.frames > 60 ? 1.5 : 0.5)
                guard m.triangleCount > 100 else { done.resume(returning: nil); return }
                say(1, m)
                let onFloor = self.recipe.reach != nil && !self.face
                if onFloor, let g = self.ground { m = m.withoutFloor(at: g, band: max(0.012, voxel * 1.6)) }
                m.removeCrumbs(share: self.recipe.reach == nil ? 0.004 : 0.08)
                m.smooth(passes: self.recipe.smoothing)
                say(2, m)
                m.mend(widest: voxel * 12)
                if m.triangleCount > 500_000 { m = m.simplified(to: 500_000) }
                say(3, m)
                guard !m.isEmpty else { done.resume(returning: nil); return }
                let b = m.bounds, floor = onFloor ? (self.ground ?? b.min.y) : b.min.y
                m = m.transformed(offset: Vec3(-b.center.x, -floor, -b.center.z))
                done.resume(returning: Result(mesh: m, hasFloor: onFloor && self.ground != nil))
            }
        }
    }
}

#if targetEnvironment(simulator)
/// The simulator has no LiDAR: walk around a stored model instead, so that everything after the sensor can be tried out.
extension ScanSession {
    static var demo: Mesh?

    private func replay() {
        guard let mesh = Self.demo else { trouble = .noSensor; return }
        let rays = RayCaster(mesh), b = mesh.bounds, room = subject == .room, w = 192, h = 256, fx: Float = 200
        var i = 0
        func next() {
            guard trouble == nil else { return }
            let a = Float(i) * 0.035 + 0.4, mid = Vec3(b.center.x, room ? 1.4 : b.center.y, b.center.z), far = room ? 0 : max(b.size.y * 0.95, max(b.size.x, b.size.z) * 1.1) + b.size.z / 2
            let pose = room ? Pose.looking(from: mid, to: mid + Vec3(sin(a), -0.15, cos(a))) : Pose.looking(from: mid + Vec3(sin(a) * far, b.size.y * 0.12, cos(a) * far), to: mid)
            var f = DepthFrame(width: w, height: h, depth: Array(repeating: 0, count: w * h), fx: fx, fy: fx, cx: Float(w) / 2 - 0.5, cy: Float(h) / 2 - 0.5, pose: pose)
            let cam = f
            f.depth.withUnsafeMutableBufferPointer { out in
                let out = out.baseAddress!
                DispatchQueue.concurrentPerform(iterations: h) { v in
                    for u in 0..<w {
                        let d = pose.rotate(cam.cameraPoint(u, v, 1)), l = length(d)
                        var t = rays.hit(pose.t, d / l) ?? .infinity
                        if !room, d.y < 0 { t = min(t, -(pose.t.y) / (d.y / l)) }
                        out[v * w + u] = t.isFinite ? t / l : 0
                    }
                }
            }
            stage.camera(pose)
            i += 1
            take(f, toWorld: matrix_identity_float4x4, lost: false, time: Double(i) * 0.1)
            work.asyncAfter(deadline: .now() + 0.02) { next() }
        }
        work.async { next() }
    }
}
#endif
