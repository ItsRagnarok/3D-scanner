import SceneKit
import SwiftUI
import ScanCore

enum Look: String, CaseIterable { case color, clay, wire, points, depth
    var name: String { ["Culoare", "Ghips", "Plasă", "Puncte", "Adâncime"][Self.allCases.firstIndex(of: self)!] }
    var isDark: Bool { self == .points || self == .depth }
}

/// The scene behind every screen that shows a finished model.
final class ModelStage {
    let scene = SCNScene(), camera = SCNNode()
    private let body = SCNNode(), extras = SCNNode(), shadow = SCNNode()
    private(set) var bounds = Bounds(min: .zero, max: Vec3(1, 1, 1))

    init() {
        camera.camera = SCNCamera()
        camera.camera!.fieldOfView = 34
        let sun = SCNNode(), fill = SCNNode(), sky = SCNNode()
        sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 900
        sun.light!.castsShadow = true; sun.light!.shadowMode = .deferred; sun.light!.shadowRadius = 6; sun.light!.shadowSampleCount = 16
        sun.light!.shadowColor = UIColor(white: 0, alpha: 0.32); sun.light!.shadowMapSize = CGSize(width: 2048, height: 2048); sun.light!.automaticallyAdjustsShadowProjection = true
        sun.eulerAngles = SCNVector3(-0.95, 0.65, 0)
        fill.light = SCNLight(); fill.light!.type = .directional; fill.light!.intensity = 230
        fill.eulerAngles = SCNVector3(-0.2, -1.4, 0)
        sky.light = SCNLight(); sky.light!.type = .ambient; sky.light!.intensity = 250; sky.light!.color = UIColor(red: 0.93, green: 0.95, blue: 1, alpha: 1)
        for n in [sun, fill, sky, body, extras, shadow, camera] { scene.rootNode.addChildNode(n) }
    }

    func show(_ model: Model, look: Look, inside: Bool = false) {
        show(model.mesh, look: look, inside: inside, painted: look == .color ? painted(model) : nil)
    }

    /// Unpacking the picture takes a moment: keep the last one.
    private var lastPainted: (Data, SCNGeometry)?
    private func painted(_ m: Model) -> SCNGeometry? {
        if let l = lastPainted, l.0 == m.picture { return l.1 }
        guard let g = SCNGeometry.painted(m) else { return nil }
        lastPainted = (m.picture!, g)
        return g
    }

    func show(_ m: Mesh, look: Look, tint: UIColor = .white, inside: Bool = false, holes: Bool = false, ground: Bool = true, painted: SCNGeometry? = nil) {
        bounds = m.bounds
        for n in body.childNodes { n.removeFromParentNode() }
        let size = max(bounds.size.x, bounds.size.y, bounds.size.z, 0.01)
        // Soft shade in folds and corners brings the relief out.
        camera.camera!.screenSpaceAmbientOcclusionIntensity = look == .clay ? 1.3 : 0
        camera.camera!.screenSpaceAmbientOcclusionRadius = CGFloat(size * 0.025)
        if let painted {
            painted.firstMaterial!.isDoubleSided = !inside
            depthMaterial = nil
            body.addChildNode(SCNNode(geometry: painted))
        } else if look == .points {
            // Enough points to read the shape, not so many that it turns solid.
            let step = max(1, m.positions.count / 60_000), pick = stride(from: 0, to: m.positions.count, by: step), colored = m.colors.count == m.positions.count
            body.addChildNode(SCNNode(geometry: .points(pick.map { m.positions[$0] }, colors: pick.map { colored ? linear(m.colors[$0]) : Vec3(0.8, 0.8, 0.8) }, size: 7)))
        } else {
            let g = SCNGeometry.surface(m, colors: look == .color), mat = SCNMaterial()
            mat.lightingModel = .lambert
            mat.diffuse.contents = look == .color ? UIColor.white : tint
            // A room is seen through its near walls; elsewhere the back only shows through openings.
            mat.isDoubleSided = !inside
            if look == .depth {
                mat.lightingModel = .constant
                mat.shaderModifiers = [.surface: """
                #pragma arguments
                float nearest;
                float farthest;
                #pragma body
                float t = clamp((-_surface.position.z - nearest) / (farthest - nearest), 0.0, 0.9999) * 4.0;
                float3 c[5] = { float3(0.95, 0.87, 0.07), float3(1.0, 0.32, 0.05), float3(0.87, 0.06, 0.15), float3(0.25, 0.04, 0.48), float3(0.02, 0.03, 0.28) };
                int i = int(t);
                _surface.diffuse = float4(mix(c[i], c[i + 1], t - float(i)), 1.0);
                """]
                depthMaterial = mat
            } else { depthMaterial = nil }
            g.materials = [mat]
            body.addChildNode(SCNNode(geometry: g))
            if holes {
                // The inside shows blue through every opening.
                mat.isDoubleSided = false
                let back = g.copy() as! SCNGeometry, m = SCNMaterial.flat(UIColor(Color.marker))
                m.cullMode = .front
                back.materials = [m]
                let n = SCNNode(geometry: back)
                n.castsShadow = false
                body.addChildNode(n)
            }
            if look == .wire {
                let lines = g.copy() as! SCNGeometry, l = SCNMaterial.flat(UIColor(white: 0.09, alpha: 0.75))
                l.fillMode = .lines; l.isDoubleSided = !inside
                lines.materials = [l]
                body.addChildNode(SCNNode(geometry: lines))
            }
        }
        shadow.isHidden = look.isDark || inside || !ground
        let plane = SCNPlane(width: CGFloat(size * 6), height: CGFloat(size * 6))
        plane.firstMaterial!.lightingModel = .shadowOnly
        shadow.geometry = plane
        shadow.eulerAngles.x = -.pi / 2
        shadow.simdPosition = SIMD3(bounds.center.x, bounds.min.y, bounds.center.z)
        // A different model needs a new viewpoint; an edited one keeps the view the finger chose.
        if let v = view, let f = framed, length(f.size - bounds.size) > length(f.size) * 0.4 { frame(aspect: v.aspect, fill: v.fill, yaw: v.yaw, pitch: v.pitch) }
        else if let v = view { depths(v.distance) }
    }
    private var depthMaterial: SCNMaterial?

    /// Moves the camera so that the whole model fills the view.
    func frame(aspect: Float, fill: Float = 0.82, yaw: Float = 0.6, pitch: Float = 0.2) {
        let s = bounds.size, half = tan(Float(camera.camera!.fieldOfView) * .pi / 360) // vertical
        let wide = (s.x * s.x + s.z * s.z).squareRoot(), tall = s.y * cos(pitch) + wide * 0.9 * sin(pitch)
        let d = max(tall, wide / aspect) / (fill * 2 * half) + max(s.x, s.z) * 0.35
        let dir = Vec3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        target = bounds.center
        framed = bounds
        view = (aspect, fill, yaw, pitch, d)
        camera.simdTransform = Pose.looking(from: target + dir * d, to: target).matrix
        camera.camera!.zNear = Double(d * 0.01); camera.camera!.zFar = Double(d * 12)
        depths(d)
    }
    private var framed: Bounds?
    private var view: (aspect: Float, fill: Float, yaw: Float, pitch: Float, distance: Float)?

    private func depths(_ d: Float) {
        let r = max((bounds.size.x * bounds.size.x + bounds.size.z * bounds.size.z).squareRoot(), bounds.size.y) / 2
        depthMaterial?.setValue(d - r, forKey: "nearest"); depthMaterial?.setValue(d + r, forKey: "farthest")
    }
    private(set) var target = Vec3.zero

    /// Lines, dots and beds drawn beside the model.
    func decorate(_ nodes: [SCNNode]) {
        for n in extras.childNodes { n.removeFromParentNode() }
        nodes.forEach(extras.addChildNode)
    }

    static func dot(_ p: Vec3, _ r: Float, _ c: UIColor) -> SCNNode {
        let s = SCNSphere(radius: CGFloat(r)), n = SCNNode(geometry: s)
        s.firstMaterial = .flat(c); s.firstMaterial!.readsFromDepthBuffer = false
        n.simdPosition = p; n.renderingOrder = 20; n.castsShadow = false
        return n
    }

    static func rod(_ a: Vec3, _ b: Vec3, _ r: Float, _ c: UIColor, onTop: Bool = true) -> SCNNode {
        let l = length(b - a), g = SCNCylinder(radius: CGFloat(r), height: CGFloat(l)), n = SCNNode(geometry: g)
        g.firstMaterial = .flat(c); g.firstMaterial!.readsFromDepthBuffer = !onTop
        n.simdPosition = (a + b) / 2
        n.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(b - a))
        n.renderingOrder = onTop ? 19 : 0; n.castsShadow = false
        return n
    }
}

struct ModelView: UIViewRepresentable {
    let stage: ModelStage
    var onTap: ((Vec3) -> Void)?

    func makeCoordinator() -> Tapper { Tapper() }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.scene = stage.scene
        v.pointOfView = stage.camera
        v.backgroundColor = .clear
        v.antialiasingMode = .multisampling4X
        v.allowsCameraControl = true
        v.defaultCameraController.interactionMode = .orbitTurntable
        v.defaultCameraController.minimumVerticalAngle = -30
        v.defaultCameraController.maximumVerticalAngle = 89
        v.isAccessibilityElement = true
        v.accessibilityLabel = "Model 3D. Trage ca să îl rotești."
        context.coordinator.view = v
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Tapper.tap)))
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) {
        context.coordinator.onTap = onTap
        v.pointOfView = stage.camera
        v.defaultCameraController.target = SCNVector3(stage.target)
    }

    final class Tapper: NSObject {
        weak var view: SCNView?
        var onTap: ((Vec3) -> Void)?
        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let view, let onTap else { return }
            let hits = view.hitTest(g.location(in: view), options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .backFaceCulling: false])
            if let h = hits.first(where: { ($0.node.geometry?.elements.first?.primitiveType ?? .line) == .triangles && !($0.node.geometry is SCNPlane) && !($0.node.geometry is SCNSphere) && !($0.node.geometry is SCNCylinder) }) {
                onTap(Vec3(h.worldCoordinates.x, h.worldCoordinates.y, h.worldCoordinates.z))
            }
        }
    }
}

/// A model that fills the space it is given and can be turned with a finger.
struct ModelCanvas: View {
    let stage: ModelStage
    var yaw: Float = 0.6
    var pitch: Float = 0.2
    var fill: Float = 0.82
    var onTap: ((Vec3) -> Void)?
    var body: some View {
        GeometryReader { g in
            ModelView(stage: stage, onTap: onTap)
                .onChange(of: g.size, initial: true) { _, s in
                    if s.height > 1 { stage.frame(aspect: Float(s.width / s.height), fill: fill, yaw: yaw, pitch: pitch) }
                }
        }
    }
}

extension Subject {
    var pitch: Float { switch self { case .room: 0.7; case .model: 0.5; case .person: 0.08; default: 0.2 } }
}

enum Snapshot {
    private static let turn = NSLock()

    /// The picture for the library.
    static func png(_ m: Model, subject: Subject) -> Data? { png(m.mesh, subject: subject, painted: SCNGeometry.painted(m)) }

    static func png(_ m: Mesh, subject: Subject, look: Look = .color, square: Bool = false, painted: SCNGeometry? = nil) -> Data? {
        // SceneKit can crash when two renderers are made at the same moment.
        turn.lock(); defer { turn.unlock() }
        let r = SCNRenderer(device: nil), s = ModelStage()
        s.show(m, look: look, inside: subject == .room, ground: !square, painted: painted)
        s.frame(aspect: square ? 1 : 1.4, fill: square ? 0.92 : 0.78, yaw: 0.55, pitch: subject.pitch)
        r.scene = s.scene
        r.pointOfView = s.camera
        return r.snapshot(atTime: 0, with: square ? CGSize(width: 240, height: 240) : CGSize(width: 840, height: 600), antialiasingMode: .multisampling4X).pngData()
    }
}
