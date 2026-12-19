import Foundation
import PhotonsCore

/// 787 — a size measurement taken by encoding a few small patches with the **real** encoder.
///
/// The numbers are the exact bytes `Exporter.data(_:options:)` produced for the sampled mosaic, not a
/// formula per format: JPEG/HEIC/AVIF/PNG/TIFF (and their HDR paths) all have their own entropy
/// models, so the only honest source is the encoder that will write the file.
public struct ExportSizeSample: Sendable, Equatable {
    /// Measured bytes of the sampled mosaic (sum of the encoded patches).
    public let bytes: Int
    /// Pixels covered by the sample (sum of patch areas before any extrapolation).
    public let sourcePixels: Int
    /// Total pixels of the predicted output (sum of the full input frames).
    public let outputPixels: Int
    /// Number of photographs sampled (≤ 3).
    public let patches: Int

    public init(bytes: Int, sourcePixels: Int, outputPixels: Int, patches: Int) {
        self.bytes = bytes
        self.sourcePixels = sourcePixels
        self.outputPixels = outputPixels
        self.patches = patches
    }
}

public enum ExportFileSizeEstimate {

    /// Long edge of one sampled patch. 512 keeps noise/high-frequency statistics close to the full
    /// frame while bounding each encode to a quarter megapixel (≤ 3 encodes per estimate).
    public static let maxPatchEdge = 512

    /// Sample at most three patches (centre crops, long edge ≤ 512 px) of the **selected** photographs
    /// through `Exporter.data(_:options:)` — the same encoder the real export uses — then scale by
    /// pixel count. Errors inside the encoder return `nil` rather than throwing: a failed estimate
    /// must never block an export.
    ///
    /// - Parameter images: already-rendered `DisplayImage`s for the selected photos (the caller
    ///   passes the same SDR/HDR kind the export will use).
    public static func estimate(images: [DisplayImage], options: ExportOptions) throws -> ExportSizeSample? {
        let sampled = Array(images.prefix(3))
        guard !sampled.isEmpty else { return nil }

        // Predicted output pixels are the full frames, not the patches: the caller's images are the
        // pictures at their export size. Overflow-safe accumulation.
        var outputPixels = 0
        for image in images {
            guard image.width > 0, image.height > 0 else { continue }
            let (pixels, overflow) = image.width.multipliedReportingOverflow(by: image.height)
            guard !overflow else { return nil }
            let (sum, sumOverflow) = outputPixels.addingReportingOverflow(pixels)
            guard !sumOverflow else { return nil }
            outputPixels = sum
        }

        var totalBytes = 0
        var sourcePixels = 0
        for image in sampled {
            guard image.width > 0, image.height > 0,
                  image.rgba.count == image.width * image.height * 4 else { return nil }
            // Centre crop, not a resample: no interpolation blur, so the noise/high-frequency
            // statistics the encoder sees stay those of the actual photograph.
            let patch = centerPatch(image, maxEdge: maxPatchEdge)
            let patchPixels = patch.width * patch.height
            guard patchPixels > 0 else { return nil }
            do {
                let encoded = try Exporter.data(patch, options: options)
                guard encoded.count > 0 else { return nil }
                let (nextBytes, bytesOverflow) = totalBytes.addingReportingOverflow(encoded.count)
                let (nextPixels, pixelsOverflow) = sourcePixels.addingReportingOverflow(patchPixels)
                guard !bytesOverflow, !pixelsOverflow else { return nil }
                totalBytes = nextBytes
                sourcePixels = nextPixels
            } catch {
                // One un-encodable patch makes the whole estimate unknown; never throw to the sheet.
                return nil
            }
        }
        guard totalBytes > 0, sourcePixels > 0 else { return nil }
        return ExportSizeSample(bytes: totalBytes, sourcePixels: sourcePixels,
                                outputPixels: outputPixels, patches: sampled.count)
    }

    /// Extrapolate a sample to `outputPixels` by pixel count. Returns `nil` when the sample or target
    /// is unusable (zero/negative pixels or bytes, or a non-finite/overflowing result).
    public static func bytes(from sample: ExportSizeSample, outputPixels: Int) -> Int? {
        guard sample.sourcePixels > 0, outputPixels > 0, sample.bytes > 0 else { return nil }
        let scaled = Double(sample.bytes) * Double(outputPixels) / Double(sample.sourcePixels)
        guard scaled.isFinite, scaled >= 0, scaled < Double(Int.max) else { return nil }
        return Int(scaled.rounded())
    }

    /// Format for the sheet, byte-identical to the sheet's post-export `byteText` thresholds (binary
    /// 1024 / 1 048 576) with the `≈ ` prefix that marks it as an estimate.
    public static func text(forBytes bytes: Int) -> String {
        if bytes >= 1_048_576 { return String(format: "≈ %.1f MB", Double(bytes) / 1_048_576) }
        if bytes >= 1024 { return String(format: "≈ %.0f KB", Double(bytes) / 1024) }
        return "≈ \(bytes) B"
    }

    // MARK: - centre patch

    /// Centre crop to `maxEdge` on both sides, preserving the linear companion (HLG/PQ encoders read
    /// it) so an HDR estimate measures the same pixels the real encoder would receive.
    static func centerPatch(_ image: DisplayImage, maxEdge: Int) -> DisplayImage {
        let w = image.width, h = image.height
        let pw = min(w, maxEdge), ph = min(h, maxEdge)
        if pw == w && ph == h { return image }
        let x0 = (w - pw) / 2
        let y0 = (h - ph) / 2
        let patch = cropRGBA(image.rgba, width: w, height: h,
                             x0: x0, y0: y0, outWidth: pw, outHeight: ph)
        let linear: LinearPixels? = image.linear.map { source in
            guard source.width == w, source.height == h else { return source }
            let cropped = cropRGBA(source.rgba, width: w, height: h,
                                   x0: x0, y0: y0, outWidth: pw, outHeight: ph)
            return LinearPixels(width: pw, height: ph, rgba: cropped, primaries: source.primaries)
        }
        return DisplayImage(width: pw, height: ph, rgba: patch, primaries: image.primaries,
                            bitDepth: image.bitDepth, linear: linear)
    }

    private static func cropRGBA(_ rgba: [Float16], width: Int, height: Int,
                                 x0: Int, y0: Int, outWidth: Int, outHeight: Int) -> [Float16] {
        var out = [Float16](repeating: 0, count: outWidth * outHeight * 4)
        let rowValues = outWidth * 4
        for y in 0..<outHeight {
            let src = ((y0 + y) * width + x0) * 4
            let dst = y * rowValues
            out.replaceSubrange(dst..<(dst + rowValues),
                                with: rgba[src..<(src + rowValues)])
        }
        return out
    }
}
