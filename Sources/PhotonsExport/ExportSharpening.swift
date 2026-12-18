import Foundation
import PhotonsCore

/// 641/647 — output sharpening for an export: an unsharp mask applied to the display-referred
/// `rgba` pixels and the HDR `linear` companion after sizing/gain-map trimming and before the
/// watermark. Default is `.identity` (`amount == 0`), so an older preset never enters this path and
/// keeps its exact output bytes.
/// 654 — horizontal, vertical and merge passes run per-row via `concurrentPerform`, bit-identical to serial.
public struct OutputSharpening: Sendable, Equatable, Codable {
    /// 0…150 (percent). 0 = off.
    public var amount: Double
    /// 0.5…3.0 output pixels; the Gaussian σ.
    public var radius: Double
    /// 0…100. 0 = sharpen every pixel; larger values suppress the effect in low-contrast areas.
    public var masking: Double

    public static let identity = OutputSharpening()

    public var isActive: Bool { amount > 0 }

    public init(amount: Double = 0, radius: Double = 1.0, masking: Double = 0) {
        self.amount = amount
        self.radius = radius
        self.masking = masking
    }
}

public enum ExportSharpening {
    public static let amountRange = 0.0...150.0
    public static let radiusRange = 0.5...3.0
    public static let maskingRange = 0.0...100.0

    /// Unsharp mask on the display-referred `DisplayImage.rgba` (Float16 RGB; alpha untouched).
    ///
    /// `amount == 0` returns `image` unchanged (no copy). `radius` is in output pixels (separable
    /// Gaussian, σ = radius, kernel support ±ceil(3σ), clamped edges). Masking uses one smooth
    /// (linear) step on the pixel's luma difference against the blurred image:
    /// `weight = min(1, |luma - luma_blurred| / threshold)` where
    /// `threshold = 0.02 + masking/100 * 0.30`; `masking == 0` sets `weight = 1` everywhere.
    /// `out = clamp(p + (amount/100) * weight * (p - blurred), 0, 1)` per RGB channel. Alpha,
    /// `primaries` and `bitDepth` pass through untouched.
    ///
    /// 647 — when the image carries a `linear` companion (HDR export), its RGB also goes through the
    /// same unsharp mask with the same kernel and clamped parameters. The linear domain keeps
    /// extended-range highlights: only a lower clamp at 0 is applied, never an upper clamp at 1.
    /// Its masking weight compares the mean of R/G/B against the mean of the blurred values with
    /// the same absolute threshold. Alpha and each frame's own primaries pass through untouched.
    public static func apply(_ image: DisplayImage, _ sharpening: OutputSharpening) -> DisplayImage {
        let amount = min(max(sharpening.amount, amountRange.lowerBound), amountRange.upperBound)
        guard amount > 0 else { return image }
        let w = image.width, h = image.height
        guard w > 0, h > 0, image.rgba.count == w * h * 4 else { return image }

        let radius = min(max(sharpening.radius, radiusRange.lowerBound), radiusRange.upperBound)
        let masking = min(max(sharpening.masking, maskingRange.lowerBound), maskingRange.upperBound)
        let (kernel, support) = gaussianKernel(sigma: radius)

        // Float RGB buffers: `src` holds the original pixels, `tmp` the horizontal blur, and `src`
        // then receives the vertical blur (the original is still readable from `image.rgba`).
        // 766 — allocated once and reused by the linear half; every element is written by the
        // per-row fill / blur / unsharp passes, so uninitialized allocation is safe.
        let pixelCount = w * h
        let bufferCount = pixelCount * 3
        let rgba = image.rgba
        var src = [Float](unsafeUninitializedCapacity: bufferCount) { srcBuf, initializedCount in
            fillSource(rgba, width: w, height: h, into: srcBuf)
            initializedCount = bufferCount
        }
        var tmp = [Float](unsafeUninitializedCapacity: bufferCount) { _, initializedCount in
            initializedCount = bufferCount
        }

        // Horizontal + vertical passes with clamped edges (per-row parallel, bit-identical).
        separableBlur(src: &src, tmp: &tmp, width: w, height: h,
                      kernel: kernel, support: support)

        // Unsharp mask with the luma-difference mask. Rec.709 luma weights on display-referred RGB.
        let gain = amount / 100
        let threshold = masking > 0 ? 0.02 + (masking / 100) * 0.30 : 0
        let displayPixels = rgba
        var out = [Float16](unsafeUninitializedCapacity: pixelCount * 4) { outBuf, initializedCount in
            displayPixels.withUnsafeBufferPointer { rgbaBuf in
                src.withUnsafeBufferPointer { srcBuf in
                    DispatchQueue.concurrentPerform(iterations: h) { y in
                        let row = y * w
                        for x in 0..<w {
                            let i = row + x
                            let o = i * 4
                            let t = i * 3
                            let pr = Double(rgbaBuf[o]), pg = Double(rgbaBuf[o + 1]), pb = Double(rgbaBuf[o + 2])
                            let br = Double(srcBuf[t]), bg = Double(srcBuf[t + 1]), bb = Double(srcBuf[t + 2])
                            var weight = 1.0
                            if masking > 0 {
                                let luma = 0.2126 * pr + 0.7152 * pg + 0.0722 * pb
                                let lumaBlurred = 0.2126 * br + 0.7152 * bg + 0.0722 * bb
                                weight = min(1.0, abs(luma - lumaBlurred) / threshold)
                            }
                            let k = gain * weight
                            outBuf[o] = clip(pr + k * (pr - br))
                            outBuf[o + 1] = clip(pg + k * (pg - bg))
                            outBuf[o + 2] = clip(pb + k * (pb - bb))
                            outBuf[o + 3] = rgbaBuf[o + 3]
                        }
                    }
                }
            }
            initializedCount = pixelCount * 4
        }
        let sharpenedLinear: LinearPixels?
        if let linear = image.linear, linear.rgba.count == pixelCount * 4 {
            sharpenedLinear = sharpenLinear(linear, width: w, height: h,
                                            src: &src, tmp: &tmp,
                                            kernel: kernel, support: support,
                                            gain: gain, masking: masking,
                                            threshold: threshold)
        } else {
            sharpenedLinear = image.linear
        }
        return DisplayImage(width: w, height: h, rgba: out,
                            primaries: image.primaries, bitDepth: image.bitDepth,
                            linear: sharpenedLinear)
    }

    /// 766 — fill the interleaved Float RGB buffer from an RGBA Float16 image, one row per worker.
    private static func fillSource(_ rgba: [Float16], width w: Int, height h: Int,
                                   into srcBuf: UnsafeMutableBufferPointer<Float>) {
        rgba.withUnsafeBufferPointer { rgbaBuf in
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let row = y * w
                for x in 0..<w {
                    let i = row + x
                    let o = i * 4
                    let t = i * 3
                    srcBuf[t] = Float(rgbaBuf[o])
                    srcBuf[t + 1] = Float(rgbaBuf[o + 1])
                    srcBuf[t + 2] = Float(rgbaBuf[o + 2])
                }
            }
        }
    }

    /// 647 — the same separable Gaussian + unsharp mask on the HDR `linear` companion. Output is
    /// clamped at 0 only; extended-range values above 1 (or above the source edge) are preserved.
    /// 766 — reuses the caller's `src`/`tmp` buffers and refills `src` per row in parallel.
    private static func sharpenLinear(_ linear: LinearPixels, width w: Int, height h: Int,
                                       src: inout [Float], tmp: inout [Float],
                                       kernel: [Double], support: Int,
                                       gain: Double, masking: Double,
                                       threshold: Double) -> LinearPixels {
        let pixelCount = w * h
        let rgba = linear.rgba
        src.withUnsafeMutableBufferPointer { srcBuf in
            fillSource(rgba, width: w, height: h, into: srcBuf)
        }

        // Horizontal + vertical passes with clamped edges (per-row parallel, bit-identical).
        separableBlur(src: &src, tmp: &tmp, width: w, height: h,
                      kernel: kernel, support: support)

        var out = [Float16](unsafeUninitializedCapacity: pixelCount * 4) { outBuf, initializedCount in
            rgba.withUnsafeBufferPointer { rgbaBuf in
                src.withUnsafeBufferPointer { srcBuf in
                    DispatchQueue.concurrentPerform(iterations: h) { y in
                        let row = y * w
                        for x in 0..<w {
                            let i = row + x
                            let o = i * 4
                            let t = i * 3
                            let pr = Double(rgbaBuf[o]), pg = Double(rgbaBuf[o + 1]), pb = Double(rgbaBuf[o + 2])
                            let br = Double(srcBuf[t]), bg = Double(srcBuf[t + 1]), bb = Double(srcBuf[t + 2])
                            var weight = 1.0
                            if masking > 0 {
                                let mean = (pr + pg + pb) / 3
                                let meanBlurred = (br + bg + bb) / 3
                                weight = min(1.0, max(0.0, abs(mean - meanBlurred) / threshold))
                            }
                            let k = gain * weight
                            outBuf[o] = clipLinear(pr + k * (pr - br))
                            outBuf[o + 1] = clipLinear(pg + k * (pg - bg))
                            outBuf[o + 2] = clipLinear(pb + k * (pb - bb))
                            outBuf[o + 3] = rgbaBuf[o + 3]
                        }
                    }
                }
            }
            initializedCount = pixelCount * 4
        }
        return LinearPixels(width: w, height: h, rgba: out, primaries: linear.primaries)
    }

    /// 654 — separable Gaussian blur shared by the display-referred and linear paths. Each row of
    /// the horizontal and vertical passes is independent, so both run via `concurrentPerform`;
    /// the arithmetic, summation order and types match the serial implementation bit for bit.
    private static func separableBlur(src: inout [Float], tmp: inout [Float],
                                      width w: Int, height h: Int,
                                      kernel: [Double], support: Int) {
        // Horizontal pass with clamped edges.
        src.withUnsafeBufferPointer { srcBuf in
            tmp.withUnsafeMutableBufferPointer { tmpBuf in
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    let row = y * w
                    for x in 0..<w {
                        var r = 0.0, g = 0.0, b = 0.0
                        for k in -support...support {
                            let sx = min(max(x + k, 0), w - 1)
                            let t = (row + sx) * 3
                            let weight = kernel[k + support]
                            r += Double(srcBuf[t]) * weight
                            g += Double(srcBuf[t + 1]) * weight
                            b += Double(srcBuf[t + 2]) * weight
                        }
                        let t = (row + x) * 3
                        tmpBuf[t] = Float(r)
                        tmpBuf[t + 1] = Float(g)
                        tmpBuf[t + 2] = Float(b)
                    }
                }
            }
        }

        // Vertical pass with clamped edges.
        tmp.withUnsafeBufferPointer { tmpBuf in
            src.withUnsafeMutableBufferPointer { srcBuf in
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    let row = y * w
                    for x in 0..<w {
                        var r = 0.0, g = 0.0, b = 0.0
                        for k in -support...support {
                            let sy = min(max(y + k, 0), h - 1)
                            let t = (sy * w + x) * 3
                            let weight = kernel[k + support]
                            r += Double(tmpBuf[t]) * weight
                            g += Double(tmpBuf[t + 1]) * weight
                            b += Double(tmpBuf[t + 2]) * weight
                        }
                        let t = (row + x) * 3
                        srcBuf[t] = Float(r)
                        srcBuf[t + 1] = Float(g)
                        srcBuf[t + 2] = Float(b)
                    }
                }
            }
        }
    }

    /// Normalised 1-D Gaussian weights for offsets -support…support.
    private static func gaussianKernel(sigma: Double) -> (kernel: [Double], support: Int) {
        let support = max(1, Int(ceil(3 * sigma)))
        var kernel = [Double](repeating: 0, count: 2 * support + 1)
        var wet = 0.0
        for d in -support...support {
            let v = exp(-0.5 * Double(d * d) / (sigma * sigma))
            kernel[d + support] = v
            wet += v
        }
        for i in kernel.indices { kernel[i] /= wet }
        return (kernel, support)
    }

    private static func clip(_ v: Double) -> Float16 {
        Float16(min(max(v, 0), 1))
    }

    private static func clipLinear(_ v: Double) -> Float16 {
        Float16(max(v, 0))
    }
}
