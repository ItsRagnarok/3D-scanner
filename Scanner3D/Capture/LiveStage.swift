import ARKit
import SceneKit
import SwiftUI
import ScanCore

/// What is seen while scanning: the laser's points coloured by distance, and the mesh as it grows.
final class LiveStage {
    let scene = SCNScene()
    private let model = SCNNode(), cloud = SCNNode(), dark = SCNNode(), eye = SCNNode()
    private var parts: [BlockKey: SCNNode] = [:]
    private let fill: SCNMaterial, wire: SCNMaterial

    init(tint: UIColor) {
        fill = .flat(tint.scaled(0.8))
        fill.lightingModel = .lambert
        wire = .flat(UIColor(white: 1, alpha: 0.55))
        wire.fillMode = .lines
        let black = SCNSphere(radius: 60)
        black.segmentCount = 12
        black.firstMaterial = .flat(UIColor(red: 0.063, green: 0.067, blue: 0.078, alpha: 1))
        black.firstMaterial!.cullMode = .front
        black.firstMaterial!.writesToDepthBuffer = false
        dark.geometry = black
        dark.renderingOrder = -10
        for n in [dark, model, cloud, eye] { scene.rootNode.addChildNode(n) }
        eye.camera = SCNCamera()
        eye.camera!.zNear = 0.02
        eye.camera!.fieldOfView = 65
        eye.camera!.zFar = 200
        let sun = SCNNode(), sky = SCNNode()
        sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 700
        sun.eulerAngles = SCNVector3(-0.9, 0.6, 0)
        sky.light = SCNLight(); sky.light!.type = .ambient; sky.light!.intensity = 450
        scene.rootNode.addChildNode(sun); scene.rootNode.addChildNode(sky)
    }

    /// LiDAR view hides the camera's picture.
    var onlyLidar = true { didSet { dark.isHidden = !onlyLidar } }

    func show(points f: DepthFrame, toWorld: Pose, correction: Pose, range: ClosedRange<Float>) {
        var at: [Vec3] = [], tint: [Vec3] = []
        let step = max(1, f.width / 64), lo = range.lowerBound, hi = min(range.upperBound, 4)
        for v in stride(from: step / 2, to: f.height, by: step) {
            for u in stride(from: step / 2, to: f.width, by: step) {
                let d = f.depth[v * f.width + u]
                guard d > 0.05, d < 6 else { continue }
                at.append(toWorld.apply(f.pose.apply(f.cameraPoint(u, v, d))))
                tint.append(Ramp.color((d - lo) / (hi - lo)))
            }
        }
        let g = at.isEmpty ? nil : SCNGeometry.points(at, colors: tint, size: 13)
        let place = (toWorld * correction.inverse).matrix
        DispatchQueue.main.async { self.cloud.geometry = g; self.model.simdTransform = place }
    }

    func show(_ changed: [(BlockKey, Mesh)]) {
        let ready = changed.map { k, m in (k, m.isEmpty ? nil : SCNGeometry.surface(m, colors: false)) }
        for case let (_, g?) in ready { g.materials = [fill] }
        DispatchQueue.main.async {
            for (k, g) in ready {
                guard let g else { self.parts.removeValue(forKey: k)?.removeFromParentNode(); continue }
                let lines = g.copy() as! SCNGeometry
                lines.materials = [self.wire]
                if let n = self.parts[k] { n.geometry = g; n.childNodes[0].geometry = lines; continue }
                let n = SCNNode(geometry: g)
                n.addChildNode(SCNNode(geometry: lines))
                self.model.addChildNode(n)
                self.parts[k] = n
            }
        }
    }

    /// For the simulator, which has no AR camera.
    func camera(_ p: Pose) { DispatchQueue.main.async { self.eye.simdTransform = p.matrix } }
    var viewpoint: SCNNode { eye }
}

/// Near yellow, far blue.
enum Ramp {
    private static let stops: [Vec3] = [Vec3(0.98, 0.94, 0.29), Vec3(1, 0.6, 0.24), Vec3(0.94, 0.27, 0.42), Vec3(0.54, 0.21, 0.72), Vec3(0.2, 0.26, 0.75)]
    static func color(_ t: Float) -> Vec3 {
        let x = max(0, min(0.9999, t)) * Float(stops.count - 1), i = Int(x)
        return stops[i] + (stops[i + 1] - stops[i]) * (x - Float(i))
    }
}

struct LiveView: UIViewRepresentable {
    let session: ScanSession

    func makeUIView(context: Context) -> SCNView {
        #if targetEnvironment(simulator)
        let v = SCNView()
        v.scene = session.stage.scene
        v.pointOfView = session.stage.viewpoint
        v.rendersContinuously = true
        #else
        let v = ARSCNView()
        v.session = session.ar
        v.scene = session.stage.scene
        v.automaticallyUpdatesLighting = false
        #endif
        v.antialiasingMode = .multisampling2X
        return v
    }
    func updateUIView(_ v: SCNView, context: Context) {}
}
