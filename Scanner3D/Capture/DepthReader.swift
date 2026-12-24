import ARKit
import ScanCore

extension Pose {
    init(_ m: simd_float4x4) {
        func v(_ c: SIMD4<Float>) -> Vec3 { Vec3(c.x, c.y, c.z) }
        self.init(x: v(m.columns.0), y: v(m.columns.1), z: v(m.columns.2), t: v(m.columns.3))
    }
    var matrix: simd_float4x4 {
        simd_float4x4(SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(t, 1))
    }
}

/// Copies what the fusion needs out of ARKit's buffers, so that the frame itself can be let go at once.
enum DepthReader {
    static func lidar(_ f: ARFrame) -> DepthFrame? {
        guard let d = f.sceneDepth else { return nil }
        let map = d.depthMap, w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        return make(f, width: w, height: h, depth: floats(map, step: 1), confidence: d.confidenceMap.map(bytes) ?? [], pose: Pose(f.camera.transform))
    }

    /// TrueDepth, in the coordinates of the face: the head may turn while the phone stays still.
    static func face(_ f: ARFrame) -> (DepthFrame, simd_float4x4)? {
        guard let data = f.capturedDepthData, let face = f.anchors.lazy.compactMap({ $0 as? ARFaceAnchor }).first(where: \.isTracked) else { return nil }
        let map = (data.depthDataType == kCVPixelFormatType_DepthFloat32 ? data : data.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)).depthDataMap
        let step = CVPixelBufferGetWidth(map) > 400 ? 2 : 1, w = CVPixelBufferGetWidth(map) / step, h = CVPixelBufferGetHeight(map) / step
        guard let frame = make(f, width: w, height: h, depth: floats(map, step: step), confidence: [], pose: Pose(face.transform.inverse * f.camera.transform)) else { return nil }
        return (frame, face.transform)
    }

    private static func make(_ f: ARFrame, width: Int, height: Int, depth: [Float], confidence: [UInt8], pose: Pose) -> DepthFrame? {
        let k = f.camera.intrinsics, size = f.camera.imageResolution
        let sx = Float(width) / Float(size.width), sy = Float(height) / Float(size.height)
        guard depth.count == width * height else { return nil }
        let (color, cw, ch) = rgb(f.capturedImage, width: 512)
        return DepthFrame(width: width, height: height, depth: depth, confidence: confidence, color: color, colorWidth: cw, colorHeight: ch,
                          fx: k.columns.0.x * sx, fy: k.columns.1.y * sy, cx: (k.columns.2.x + 0.5) * sx - 0.5, cy: (k.columns.2.y + 0.5) * sy - 0.5, pose: pose)
    }

    private static func floats(_ b: CVPixelBuffer, step: Int) -> [Float] {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(b) else { return [] }
        let w = CVPixelBufferGetWidth(b) / step, h = CVPixelBufferGetHeight(b) / step, row = CVPixelBufferGetBytesPerRow(b)
        return [Float](unsafeUninitializedCapacity: w * h) { out, n in
            for y in 0..<h {
                let line = (base + y * step * row).assumingMemoryBound(to: Float.self)
                for x in 0..<w { let d = line[x * step]; out[y * w + x] = d.isFinite ? d : 0 }
            }
            n = w * h
        }
    }

    private static func bytes(_ b: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(b) else { return [] }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        return [UInt8](unsafeUninitializedCapacity: w * h) { out, n in
            for y in 0..<h { memcpy(out.baseAddress! + y * w, base + y * row, w) }
            n = w * h
        }
    }

    /// The camera's picture is only used to tint the points.
    private static func rgb(_ b: CVPixelBuffer, width w: Int) -> ([UInt8], Int, Int) {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard CVPixelBufferGetPlaneCount(b) == 2, let yp = CVPixelBufferGetBaseAddressOfPlane(b, 0), let cp = CVPixelBufferGetBaseAddressOfPlane(b, 1) else { return ([], 0, 0) }
        let W = CVPixelBufferGetWidth(b), H = CVPixelBufferGetHeight(b), h = w * H / W, yr = CVPixelBufferGetBytesPerRowOfPlane(b, 0), cr = CVPixelBufferGetBytesPerRowOfPlane(b, 1)
        let out = [UInt8](unsafeUninitializedCapacity: w * h * 3) { out, n in
            for j in 0..<h {
                let y = j * H / h, yl = (yp + y * yr).assumingMemoryBound(to: UInt8.self), cl = (cp + y / 2 * cr).assumingMemoryBound(to: UInt8.self)
                for i in 0..<w {
                    let x = i * W / w, l = Float(yl[x]), cb = Float(cl[x / 2 * 2]) - 128, cr = Float(cl[x / 2 * 2 + 1]) - 128, k = (j * w + i) * 3
                    out[k] = UInt8(max(0, min(255, l + 1.402 * cr)))
                    out[k + 1] = UInt8(max(0, min(255, l - 0.3441 * cb - 0.7141 * cr)))
                    out[k + 2] = UInt8(max(0, min(255, l + 1.772 * cb)))
                }
            }
            n = w * h * 3
        }
        return (out, w, h)
    }
}
