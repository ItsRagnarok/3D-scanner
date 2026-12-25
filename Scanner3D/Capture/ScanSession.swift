import ARKit
import AVFoundation
import os
import SwiftUI
import ScanCore

/// Runs one scan: reads depth from ARKit, fuses it on a queue of its own and reports progress to the screen.
final class ScanSession: NSObject, ObservableObject, ARSessionDelegate, @unchecked Sendable {
    enum Phase { case aiming, scanning, paused }
    enum Trouble: Equatable { case noCamera, noSensor, failed(String) }
    enum Hint { case aim, go, floor, dark, up, down, slower, closer, farther, lost, faceLost, full, nearly, done }

    struct Result { var model: Model; var hasFloor: Bool; var photos: [KeptPhoto]; var folder: URL; var frames: Data; var diary: Data }

    /// A camera picture that came with a depth frame.
    struct Shot { var photo: Photo; var sharp: Float; var encode: () -> Data? }

    static let sectors = 36

    @Published private(set) var phase = Phase.aiming
    @Published private(set) var covered = [Bool](repeating: false, count: sectors)
    /// Directions from which the top and the bottom of the subject were in the picture; a person does not fit in it from close by.
    @Published private(set) var tops = [Bool](repeating: false, count: 12)
    @Published private(set) var bottoms = [Bool](repeating: false, count: 12)
    /// Where the phone is on the coverage ring, in radians.
    @Published private(set) var heading: Float = 0
    /// How far the subject is, and whether that is right.
    @Published private(set) var reading: DistanceGuide.Reading?
    /// Square metres scanned so far.
    @Published private(set) var area = 0.0
    @Published private(set) var hint = Hint.aim
    @Published private(set) var trouble: Trouble?

    let subject: Subject
    let face: Bool
    let recipe: Recipe
    let stage: LiveStage
    let ar = ARSession()
    let reach: Reach
    @MainActor let buzzer = Buzzer()

    private let frames = DispatchQueue(label: "scan.frames", qos: .userInteractive)
    private let work = DispatchQueue(label: "scan.fusion", qos: .userInitiated)
    private let busy = OSAllocatedUnfairLock(initialState: false)
    private var lastTime = 0.0 // frames queue

    // Only touched on `work`.
    private var volume: Volume
    private var tracker = Tracker()
    private var running = false
    private var paused = false
    private var guide: DistanceGuide
    private var pulse = Pulse()
    private var lastGuide = 0.0
    private var region: Region?
    private var ground: Float?
    private var lastPose: (Pose, Double)?
    private var waiting = Set<BlockKey>()
    private var areas: [BlockKey: Double] = [:]
    private var drawn: [BlockKey: Int] = [:]
    private var fused = 0
    private var lostFrames = 0
    /// What happened during the scan, for finding out later why it went the way it did.
    private var diary = Diary()
    private let keeper = PhotoKeeper()
    /// Every frame that was fused, for the second pass.
    private var stored: [StoredFrame] = []
    private var storeEvery = 1

    static func isSupported(face: Bool) -> Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return face ? ARFaceTrackingConfiguration.isSupported : ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
        #endif
    }

    @MainActor init(subject: Subject, face: Bool) {
        self.subject = subject; self.face = face
        recipe = Recipe(subject, face: face)
        reach = subject.reach(face: face)
        guide = DistanceGuide(reach)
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
            // The largest 4:3 picture: that is the one the depth lines up with.
            if let f = ARWorldTrackingConfiguration.supportedVideoFormats.filter({ abs($0.imageResolution.width / $0.imageResolution.height - 4 / 3) < 0.01 }).max(by: { ($0.imageResolution.width, Double($0.framesPerSecond)) < ($1.imageResolution.width, Double($1.framesPerSecond)) }) { c.videoFormat = f }
            ar.run(c, options: [.resetTracking, .removeExistingAnchors])
        }
        #endif
        UIApplication.shared.isIdleTimerDisabled = true
    }

    @MainActor func close() {
        ar.pause()
        buzzer.stop()
        holdColours(false)
        work.async { self.running = false }
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func toggle() {
        phase = phase == .scanning ? .paused : .scanning
        let on = phase == .scanning
        holdColours(true)
        work.async { self.running = on; self.paused = !on; self.lastPose = nil }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Keeps the camera from changing its white balance half way round, which would leave patches of different tint.
    private func holdColours(_ hold: Bool) {
        #if !targetEnvironment(simulator)
        guard !face, let d = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera, (try? d.lockForConfiguration()) != nil else { return }
        let mode: AVCaptureDevice.WhiteBalanceMode = hold ? .locked : .continuousAutoWhiteBalance
        if d.isWhiteBalanceModeSupported(mode) { d.whiteBalanceMode = mode }
        d.unlockForConfiguration()
        #endif
    }

    /// Share of what has to be seen, 0...1; nil where there is no natural end (a building).
    var progress: Double? {
        guard subject != .building else { return nil }
        if face { return Double(Self.faceSectors.filter { covered[$0] }.count) / Double(Self.faceSectors.count) }
        guard recipe.reach != nil else { return Double(covered.filter { $0 }.count) / Double(Self.sectors) }
        return Double(covered.filter { $0 }.count + tops.filter { $0 }.count + bottoms.filter { $0 }.count) / Double(Self.sectors + 24)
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
        let dark = (frame.lightEstimate?.ambientIntensity ?? 1000) < 220
        let time = frame.timestamp, picture = frame.capturedImage, shot: Shot? = depth.map { d in
            let k = frame.camera.intrinsics, size = frame.camera.imageResolution
            let p = Photo(width: Int(size.width), height: Int(size.height), fx: k.columns.0.x, fy: k.columns.1.y, cx: k.columns.2.x, cy: k.columns.2.y, pose: d.pose)
            return Shot(photo: p, sharp: PhotoKeeper.sharpness(picture), encode: { PhotoKeeper.jpeg(picture) })
        }
        work.async {
            self.take(depth, shot: shot, toWorld: toWorld, lost: lost && !self.face, dark: dark, time: time)
            self.busy.withLock { $0 = false }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        let t: Trouble = (error as? ARError)?.code == .cameraUnauthorized ? .noCamera : .failed(error.localizedDescription)
        DispatchQueue.main.async { self.trouble = t }
    }

    func sessionWasInterrupted(_ session: ARSession) {
        work.async { self.running = false; self.paused = true }
        DispatchQueue.main.async { if self.phase == .scanning { self.phase = .paused } }
    }

    // MARK: Fusion, on `work`

    private func take(_ frame: DepthFrame?, shot: Shot?, toWorld: simd_float4x4, lost: Bool, dark: Bool = false, time: Double) {
        guard var f = frame, !lost else {
            let h: Hint = face ? .faceLost : .lost
            _ = guide.update(nil, dt: 0)
            DispatchQueue.main.async { self.hint = h; self.reading = nil }
            return
        }
        let raw = f
        f.clean(minConfidence: recipe.confidence, range: recipe.range)
        let middle = raw.centerDistance, reading = guide.update(raw.subjectDistance(in: region), dt: Float(time - lastGuide))
        lastGuide = time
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
                // A frame that does not fit would leave a second, shifted surface.
                if tracker.isLost { lostFrames += 1; report(pose, reading: reading, fits: nil, hint: .lost); showPoints(raw, toWorld); return }
                volume.integrate(f)
                store(f)
                if var s = shot { s.photo.pose = pose; keeper.offer(s.photo, frame: fused, sharp: s.sharp, distance: reading?.distance ?? middle ?? 1, encode: s.encode) }
                fused += 1
                waiting.formUnion(volume.takeChanges())
                if fused % 3 == 0 { refresh() }
            } else if middle != nil { next = .floor }
        }
        if next == .go || next == .aim, let reading, reading.zone != .perfect { next = reading.zone == .near ? .farther : .closer }
        else if next == .go, dark { next = .dark }
        if !paused, let beat = pulse.next(reading, tooFast: next == .slower, at: time) { DispatchQueue.main.async { self.buzzer.play(beat) } }
        if running { diary.note(at: time, distance: reading?.distance, zone: reading?.zone, hint: next) }
        report(pose, reading: reading, fits: running && !face ? region.flatMap(raw.fits) : nil, hint: next)
        showPoints(raw, toWorld)
    }

    private func showPoints(_ raw: DepthFrame, _ toWorld: simd_float4x4) {
        stage.show(points: raw, toWorld: Pose(toWorld), correction: tracker.correction, range: recipe.range)
    }

    /// Remembers a frame. A long scan keeps every second one, then every fourth, so memory stays bounded.
    private func store(_ f: DepthFrame) {
        guard fused % storeEvery == 0 || keeper.kept.last?.frame == fused else { return }
        stored.append(StoredFrame(f, id: fused))
        if stored.count > 640 {
            storeEvery *= 2
            let needed = Set(keeper.kept.map(\.frame))
            stored.removeAll { $0.id % storeEvery != 0 && !needed.contains($0.id) }
        }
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

    private func report(_ pose: Pose, reading: DistanceGuide.Reading?, fits: (above: Bool, below: Bool)?, hint: Hint) {
        let back = pose.z // points from the scene to the phone
        let angle: Float
        if subject == .room { angle = atan2(-back.x, -back.z) }
        else if let c = region?.center { angle = atan2(pose.t.x - c.x, pose.t.z - c.z) }
        else { angle = atan2(back.x, back.z) }
        let mark = running && (region != nil || recipe.reach == nil) && hint != .slower && hint != .full && hint != .lost, total = areas.values.reduce(0, +)
        DispatchQueue.main.async {
            self.heading = angle
            self.reading = reading
            self.area = total
            if mark {
                let mid = Int((angle / (2 * .pi) * Float(Self.sectors)).rounded(.down)), wide = self.subject == .room ? 2 : 1
                for i in -wide...wide { self.covered[((mid + i) % Self.sectors + Self.sectors) % Self.sectors] = true }
            }
            if mark, let fits {
                let k = (Int((angle / (2 * .pi) * 12).rounded(.down)) % 12 + 12) % 12
                if fits.above { self.tops[k] = true }
                if fits.below { self.bottoms[k] = true }
            }
            var h = hint
            // Most of the way round, but one end was left out: say so before it is too late.
            if h == .go, self.recipe.reach != nil, !self.face, self.covered.filter({ $0 }).count > Self.sectors / 2 {
                let up = self.tops.filter { $0 }.count, down = self.bottoms.filter { $0 }.count
                if up < 8, up <= down { h = .up } else if down < 8 { h = .down }
            }
            if h == .go, let p = self.progress { if p >= 0.995 { h = .done } else if p > 0.75 { h = .nearly } }
            if self.phase != .aiming || h != .go { self.hint = h }
        }
    }

    // MARK: End

    /// Stops the camera and builds the final mesh. `step` runs on the main thread with the number of the stage that starts and the mesh so far.
    func finish(step: @escaping (Int, Mesh?) -> Void) async -> Result? {
        await close()
        return await withCheckedContinuation { done in
            work.async { done.resume(returning: self.build(step: step)) }
        }
    }

    private func build(step: @escaping (Int, Mesh?) -> Void) -> Result? {
        let begun = Date()
        var stamps: [Double] = []
        func say(_ n: Int, _ m: Mesh?) { stamps.append(Date().timeIntervalSince(begun)); DispatchQueue.main.async { step(n, m) } }
        let r = recipe
        keeper.close()
        guard fused > 0 else { return nil }
        say(0, volume.surface(minWeight: 0.6))
        let ground = self.ground, region = self.region, onFloor = r.reach != nil && !face
        volume = Volume(voxel: r.voxel) // the live grid has done its work; free its memory
        var v = Polish.run(&stored, coarse: r.voxel, fine: r.fine, region: region)
        // Keep only what several frames agree on; with few frames, be content with less.
        var m = v.surface(minWeight: stored.count > 60 ? 1.2 : 0.4)
        v = Volume(voxel: r.voxel)
        guard m.triangleCount > 100 else { return nil }

        say(1, nil)
        if onFloor, let g = ground { m = m.withoutFloor(at: g, band: max(0.012, r.voxel * 1.6)) }
        m.removeCrumbs(share: r.reach == nil ? 0.004 : 0.08)
        m.smooth(passes: r.smoothing)
        m.mend(widest: r.voxel * 12)
        if m.triangleCount > 900_000 { m = m.simplified(to: 900_000) }
        guard !m.isEmpty else { return nil }

        say(2, m)
        // The photos follow their depth frames' improved positions, then line up with each other to the pixel.
        let poses = Dictionary(stored.map { ($0.id, $0.pose) }, uniquingKeysWith: { a, _ in a }), slack = max(0.006, r.voxel)
        var kept = keeper.kept.filter { FileManager.default.fileExists(atPath: keeper.folder.appending(path: $0.file).path) }
        for i in kept.indices { if let p = poses[kept[i].frame] { kept[i].photo.pose = p } }
        if kept.count > 5 {
            let folder = keeper.folder, files = kept.map(\.file), width = kept.count <= 50 ? 1920 : kept.count <= 90 ? 1440 : 1080
            var photos = kept.map(\.photo)
            m = Relief.refine(m, photos: &photos, reach: r.relief, pixel: r.pixel * (1920 / Float(width)), slack: slack, load: { Studio.pixels(folder.appending(path: files[$0]), width: $1 ? width : 960) })
            for i in kept.indices { kept[i].photo = photos[i] }
        }

        say(3, m)
        m = m.simplified(to: r.budget)
        let b = m.bounds, floor = onFloor ? (ground ?? b.min.y) : b.min.y, shift = Vec3(-b.center.x, -floor, -b.center.z)
        m = m.transformed(offset: shift)
        for i in kept.indices { kept[i].photo.pose.t += shift }
        for i in stored.indices { stored[i].pose.t += shift }
        let model = Studio.paint(m, kept, folder: keeper.folder, slack: slack) ?? Model(mesh: m)
        stamps.append(Date().timeIntervalSince(begun))
        diary.finish(subject: subject.rawValue + (face ? "-face" : ""), fused: fused, lost: lostFrames, jumps: tracker.rejected, photos: kept.count, triangles: model.mesh.triangleCount, stages: stamps)
        let frames = StoredFrame.pack(stored)
        stored = []
        return Result(model: model, hasFloor: onFloor && ground != nil, photos: kept, folder: keeper.folder, frames: frames, diary: diary.encoded())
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
            let a = Float(i) * 0.035 + 0.4, mid = Vec3(b.center.x, room ? 1.4 : b.center.y + b.size.y * 0.32 * sin(Float(i) * 0.24), b.center.z), far = room ? 0 : (reach.from + reach.to) / 2 * Demo.distance + b.size.z / 2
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
            take(f, shot: i % 2 == 0 ? picture(pose, mesh, rays) : nil, toWorld: matrix_identity_float4x4, lost: false, time: Double(i) * 0.1)
            work.asyncAfter(deadline: .now() + 0.02) { next() }
        }
        work.async { next() }
    }

    /// What the camera would have seen of the sample model.
    private func picture(_ pose: Pose, _ m: Mesh, _ rays: RayCaster) -> Shot {
        let w = 480, h = 640, f: Float = 500, photo = Photo(width: w, height: h, fx: f, fy: f, cx: Float(w) / 2 - 0.5, cy: Float(h) / 2 - 0.5, pose: pose)
        return Shot(photo: photo, sharp: 1) {
            var rgba = [UInt8](repeating: 120, count: w * h * 4)
            rgba.withUnsafeMutableBufferPointer { out in
                let out = out.baseAddress!
                DispatchQueue.concurrentPerform(iterations: h) { v in
                    for u in 0..<w {
                        let d = pose.rotate(Vec3((Float(u) - Float(w) / 2 + 0.5) / f, -(Float(v) - Float(h) / 2 + 0.5) / f, -1))
                        guard let hit = rays.spot(pose.t, normalize(d)) else { continue }
                        let (a, b, c) = m.triangle(hit.triangle), k = SIMD3<Float>(m.colors[a]) * (1 - hit.u - hit.v) + SIMD3<Float>(m.colors[b]) * hit.u + SIMD3<Float>(m.colors[c]) * hit.v
                        for n in 0..<3 { out[(v * w + u) * 4 + n] = UInt8(max(0, min(255, k[n]))) }
                    }
                }
            }
            guard let p = CGDataProvider(data: Data(rgba) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let im = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
            return UIImage(cgImage: im).jpegData(compressionQuality: 0.92)
        }
    }
}
#endif
