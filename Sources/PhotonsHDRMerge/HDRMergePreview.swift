import Foundation
import CoreGraphics
import ImageIO
import PhotonsCore
import PhotonsPanorama
import PhotonsLocalization

/// 798 — the value snapshot a low-res HDR preview render returns to the window model.
public struct HDRMergePreviewResult: Equatable {
    public let image: CGImage
    public let width: Int
    public let height: Int
    public let ghostFraction: Double
    public let deghost: HDRMergeDeghost

    public init(image: CGImage, width: Int, height: Int,
                ghostFraction: Double, deghost: HDRMergeDeghost) {
        self.image = image
        self.width = width
        self.height = height
        self.ghostFraction = ghostFraction
        self.deghost = deghost
    }

    public static func == (lhs: HDRMergePreviewResult,
                           rhs: HDRMergePreviewResult) -> Bool {
        lhs.image === rhs.image
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.ghostFraction == rhs.ghostFraction
            && lhs.deghost == rhs.deghost
    }
}

/// 798 — one merge + deterministic tone map + red ghost overlay, shared by every deghost level.
public enum HDRMergePreviewRenderer {
    public static let ghostThreshold: Float = 0.05

    /// align = true, every other engine option default, `deghost` as requested. Pure merge →
    /// tone map → red ghost mask. `isCancelled` is forwarded to the engine.
    public static func render(frames: [HDRMergeFrame], deghost: HDRMergeDeghost,
                              isCancelled: (@Sendable () -> Bool)? = nil) throws -> HDRMergePreviewResult {
        var options = HDRMergeEngineOptions()
        options.align = true
        options.deghost = deghost
        let result = try HDRMergeEngine().merge(frames, options: options,
                                                progress: nil, isCancelled: isCancelled)
        let width = result.width
        let height = result.height
        let pixelCount = width * height
        let radiance = result.radiance

        // Deterministic tone map: p99.9 of the per-pixel max channel → gain 0.85 / p99.9.
        var maxima: [Float] = []
        maxima.reserveCapacity(pixelCount)
        for p in 0..<pixelCount {
            let s = p * 3
            let m = max(radiance[s], max(radiance[s + 1], radiance[s + 2]))
            if m.isFinite { maxima.append(m) }
        }
        maxima.sort()
        let p999: Float
        if maxima.isEmpty {
            p999 = 0
        } else {
            let idx = min(maxima.count - 1, Int(Double(maxima.count - 1) * 0.999))
            p999 = maxima[idx]
        }
        let gain = 0.85 / max(p999, 1e-6)

        let ghostMask = result.ghostMask
        var pixels = [UInt8](repeating: 0, count: pixelCount * 4)
        var ghostCount = 0

        for p in 0..<pixelCount {
            let s = p * 3
            // Convert through the same tone map, then keep sRGB floats for the red overlay.
            var r = toneMapped(radiance[s], gain: gain)
            var g = toneMapped(radiance[s + 1], gain: gain)
            var b = toneMapped(radiance[s + 2], gain: gain)

            if let ghostMask {
                let m = ghostMask[p]
                if m > ghostThreshold { ghostCount += 1 }
                if m > 0.05 {
                    let a = min(Float(0.75), Float(0.65) * m)
                    r = r * (1 - a) + 1.0 * a
                    g = g * (1 - a)
                    b = b * (1 - a)
                }
            }

            let o = p * 4
            pixels[o] = UInt8((min(max(r, 0), 1) * 255).rounded())
            pixels[o + 1] = UInt8((min(max(g, 0), 1) * 255).rounded())
            pixels[o + 2] = UInt8((min(max(b, 0), 1) * 255).rounded())
            pixels[o + 3] = 255
        }

        guard let image = makeCGImage(pixels: pixels, width: width, height: height) else {
            throw HDRMergePipelineError.failed("could not create preview image")
        }
        let ghostFraction = ghostMask == nil
            ? 0
            : Double(ghostCount) / Double(max(pixelCount, 1))
        return HDRMergePreviewResult(image: image, width: width, height: height,
                                     ghostFraction: ghostFraction, deghost: deghost)
    }

    private static func toneMapped(_ c: Float, gain: Float) -> Float {
        guard c.isFinite else { return 0 }
        let scaled = min(max(c * gain, 0), 1)
        let encoded: Float
        if scaled <= 0.0031308 {
            encoded = 12.92 * scaled
        } else {
            encoded = 1.055 * Float(pow(Double(scaled), 1.0 / 2.4)) - 0.055
        }
        return min(max(encoded, 0), 1)
    }

    private static func makeCGImage(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, pixels.count == width * height * 4 else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height,
                       bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)
    }
}

/// 798 — decode once at reduced size, cache the frames, and re-run the engine per deghost level.
public final class HDRMergePreviewSession {
    public let previewLongEdge: Int
    public let previewWidth: Int
    public let previewHeight: Int
    public private(set) var decodeCount = 0
    public private(set) var mergeCount = 0

    private let frames: [HDRMergeFrame]

    public init(urls: [URL], previewLongEdge: Int = 1024,
                cancellation: PanoramaCancellation = PanoramaCancellation(),
                progress: (@Sendable (String) -> Void)? = nil) throws {
        guard urls.count >= 2 else {
            throw HDRMergePipelineError.notEnoughFrames(urls.count)
        }
        try cancellation.check()
        let clampedEdge = min(2048, max(256, previewLongEdge))
        let n = urls.count

        var nativeSizes: [(width: Int, height: Int)] = []
        nativeSizes.reserveCapacity(n)
        for url in urls {
            try cancellation.check()
            guard let size = Self.nativeSize(of: url) else {
                throw HDRMergePipelineError.unreadable(url.path)
            }
            if let expected = nativeSizes.first,
               size.width != expected.width || size.height != expected.height {
                throw HDRMergePipelineError.incompatible(
                    Loc.t("尺寸不一致：{0}×{1} 与 {2}×{3}",
                          String(describing: expected.width),
                          String(describing: expected.height),
                          String(describing: size.width),
                          String(describing: size.height)))
            }
            nativeSizes.append(size)
        }
        let referenceNative = nativeSizes[0]
        let scale = Float(min(1.0,
                              Double(clampedEdge) / Double(max(referenceNative.width,
                                                               referenceNative.height))))

        let decoder: RAWDecoder
        do {
            decoder = try RAWDecoder()
        } catch {
            throw HDRMergePipelineError.failed("\(error)")
        }

        var resolved: [HDRMergeFrame] = []
        resolved.reserveCapacity(n)
        var referenceSize: (width: Int, height: Int)?
        for (i, url) in urls.enumerated() {
            try cancellation.check()
            let decoded: LinearImage
            do {
                decoded = try decoder.decode(url, options: DecodeOptions(scale: scale))
            } catch {
                throw HDRMergePipelineError.unreadable(url.path)
            }
            let img = decoded.orientation == .up ? decoded : decoded.oriented()
            let w = img.width
            let h = img.height
            if let expected = referenceSize {
                guard w == expected.width, h == expected.height else {
                    throw HDRMergePipelineError.incompatible(
                        Loc.t("尺寸不一致：{0}×{1} 与 {2}×{3}",
                              String(describing: expected.width),
                              String(describing: expected.height),
                              String(describing: w),
                              String(describing: h)))
                }
            } else {
                referenceSize = (w, h)
            }

            let pixelTotal = w * h
            var rgb = [Float](repeating: 0, count: pixelTotal * 3)
            img.rgba.withUnsafeBufferPointer { src in
                for p in 0..<pixelTotal {
                    let o = p * 4
                    let r = Float(src[o])
                    let g = Float(src[o + 1])
                    let b = Float(src[o + 2])
                    let t = p * 3
                    rgb[t] = (r.isFinite && r < 0) ? 0 : r
                    rgb[t + 1] = (g.isFinite && g < 0) ? 0 : g
                    rgb[t + 2] = (b.isFinite && b < 0) ? 0 : b
                }
            }
            resolved.append(HDRMergeFrame(width: w, height: h, rgb: rgb))
            progress?(Loc.t("解码 {0}/{1}…",
                            String(describing: i + 1),
                            String(describing: n)))
            try cancellation.check()
        }

        self.previewLongEdge = clampedEdge
        self.previewWidth = referenceSize?.width ?? referenceNative.width
        self.previewHeight = referenceSize?.height ?? referenceNative.height
        self.frames = resolved
        self.decodeCount = n
    }

    public func render(deghost: HDRMergeDeghost,
                       cancellation: PanoramaCancellation = PanoramaCancellation()) throws -> HDRMergePreviewResult {
        try cancellation.check()
        let result = try HDRMergePreviewRenderer.render(
            frames: frames, deghost: deghost,
            isCancelled: { (try? cancellation.check()) == nil })
        mergeCount += 1
        return result
    }

    private static func nativeSize(of url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let w = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue,
              w > 0, h > 0 else {
            return nil
        }
        return (w, h)
    }
}
