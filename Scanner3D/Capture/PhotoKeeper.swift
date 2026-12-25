import CoreImage
import ImageIO
import UIKit
import ScanCore

/// A picture of the surface, saved while scanning. The shape comes from the depth sensor; these give it colour and its finest relief.
struct KeptPhoto: Codable {
    var file: String
    var frame: Int
    var photo: Photo
}

/// Picks the sharpest picture for each new viewpoint, by itself, while the phone moves. Use from one queue.
final class PhotoKeeper {
    let folder: URL
    private(set) var kept: [KeptPhoto] = []
    private var sharps: [Float] = []
    private var last: Pose?
    private var best: (sharp: Float, frame: Int, photo: Photo, encode: () -> Data?)?
    private let writer = DispatchQueue(label: "scan.photos", qos: .utility)
    private static let limit = 130

    init() {
        folder = FileManager.default.temporaryDirectory.appending(path: "Photos-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// - Parameter distance: how far the surface is; what counts as a new viewpoint depends on it.
    func offer(_ photo: Photo, frame: Int, sharp: Float, distance: Float, encode: @escaping () -> Data?) {
        guard kept.count < Self.limit else { return }
        guard let last else { best = (sharp, frame, photo, encode); commit(); return }
        let apart = max((photo.pose * last.inverse).rotationAngle / 0.12, length(photo.pose.t - last.t) / max(0.02, distance * 0.12))
        guard apart > 0.5 else { return }
        if best == nil || sharp > best!.sharp { best = (sharp, frame, photo, encode) }
        if apart >= 1 { commit() }
    }

    private func commit() {
        guard let b = best else { return }
        best = nil
        last = b.photo.pose
        let name = String(format: "%03d.jpg", kept.count), url = folder.appending(path: name)
        sharps.append(b.sharp)
        kept.append(KeptPhoto(file: name, frame: b.frame, photo: b.photo))
        writer.async { autoreleasepool { try? b.encode()?.write(to: url) } }
    }

    /// Waits until everything is on disk.
    func close() {
        writer.sync {}
        guard let middle = sharps.sorted().dropFirst(sharps.count / 2).first, middle > 0 else { return }
        for i in kept.indices { kept[i].photo.crispness = (sharps[i] / middle).squareRoot() }
    }

    private static let context = CIContext()
    static func jpeg(_ b: CVPixelBuffer) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return context.jpegRepresentation(of: CIImage(cvPixelBuffer: b), colorSpace: space, options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92])
    }

    /// How crisp a camera picture is: mean step between neighbouring pixels on every eighth row.
    static func sharpness(_ b: CVPixelBuffer) -> Float {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { return 0 }
        let w = CVPixelBufferGetWidthOfPlane(b, 0), h = CVPixelBufferGetHeightOfPlane(b, 0), row = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        var sum = 0, count = 0
        for y in stride(from: h / 8, to: h * 7 / 8, by: 8) {
            let p = (base + y * row).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: w / 8, to: w * 7 / 8, by: 2) { let d = Int(p[x + 2]) - Int(p[x]); sum += d * d; count += 1 }
        }
        return Float(sum) / Float(max(count, 1))
    }
}

/// The slow, careful work on photos: reading them and painting models with them.
enum Studio {
    static func small(_ url: URL, width: Int) -> Data? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
              let im = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: width] as CFDictionary) else { return nil }
        return UIImage(cgImage: im).jpegData(compressionQuality: 0.75)
    }

    static func pixels(_ url: URL, width: Int) -> Pixels? {
        autoreleasepool {
            guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let im = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: width, kCGImageSourceShouldCache: false] as CFDictionary),
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let w = im.width, h = im.height
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            let ok = rgba.withUnsafeMutableBytes { b -> Bool in
                guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                c.draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            let rgb = [UInt8](unsafeUninitializedCapacity: w * h * 3) { out, n in
                rgba.withUnsafeBufferPointer { p in for i in 0..<(w * h) { out[i * 3] = p[i * 4]; out[i * 3 + 1] = p[i * 4 + 1]; out[i * 3 + 2] = p[i * 4 + 2] } }
                n = w * h * 3
            }
            return Pixels(width: w, height: h, rgb: rgb)
        }
    }

    /// Paints a mesh with the photos in `folder`. Nil when there are none.
    static func paint(_ mesh: Mesh, _ kept: [KeptPhoto], folder: URL, slack: Float, side: Int = 4096) -> Model? {
        guard !kept.isEmpty, !mesh.isEmpty else { return nil }
        let painter = Painter(mesh, side: side)
        var used = 0
        painter.plan(kept.map(\.photo), slack: slack)
        for (i, k) in kept.enumerated() {
            let long = max(k.photo.width, k.photo.height)
            guard let px = pixels(folder.appending(path: k.file), width: long) else { continue }
            painter.add(k.photo, px, index: i, slack: slack)
            used += 1
        }
        guard used > 0 else { return nil }
        let (skin, out) = painter.finish()
        guard let im = image(skin.rgba, side: skin.side), let jpeg = im.jpegData(compressionQuality: 0.92) else { return nil }
        return Model(mesh: out, uv: skin.uv, picture: jpeg)
    }

    static func image(_ rgba: [UInt8], side: Int) -> UIImage? {
        guard let p = CGDataProvider(data: Data(rgba) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent).map(UIImage.init(cgImage:))
    }
}

/// A finished model: the mesh and, when there were photos, the picture that goes on it.
struct Model {
    var mesh: Mesh
    var uv: [SIMD2<Float>] = []
    /// JPEG, square.
    var picture: Data?
    var isPainted: Bool { picture != nil && uv.count == mesh.indices.count }
}
