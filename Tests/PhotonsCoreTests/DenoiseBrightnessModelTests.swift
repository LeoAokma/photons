import XCTest
import Metal
@testable import PhotonsCore

/// 657 — GMW denoiser: per-pixel, luminance-dependent noise model.
///
/// The old operator scaled every gate by one global σ from the whole-frame MAD. Real sensor noise
/// is Poisson–Gaussian (`sd = √(a·y + b)`), so shot noise grows with brightness, and in bright
/// regions the local σ exceeds the frame-wide σ — thresholds become too loose there and grain is
/// kept as texture. These tests drive `PostDenoise.encodeBase` / `PostDenoise.mix` directly in the
/// operator (scene-linear) domain and measure the first-difference std retention per brightness
/// band, so the noise model is tested against the shipped Metal kernels rather than a CPU model.
final class DenoiseBrightnessModelTests: XCTestCase {

    private struct Scratch {
        let device: MTLDevice
        var cache: [String: MTLTexture] = [:]
        mutating func call(_ label: String, _ w: Int, _ h: Int,
                           _ f: MTLPixelFormat) throws -> MTLTexture {
            let key = "\(label)|\(w)x\(h)|\(f.rawValue)"
            if let t = cache[key], t.width == w, t.height == h { return t }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h,
                                                             mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else {
                throw NSError(domain: "probe", code: 1)
            }
            t.label = label
            cache[key] = t
            return t
        }
    }

    private struct RNG {
        var s: UInt32
        init(seed: UInt32) { s = seed &* 2654435761 &+ 12345 }
        mutating func next() -> Double {
            s = s &* 1664525 &+ 1013904223
            return (Double(s >> 8) + 0.5) / Double(1 << 24)
        }
        mutating func normal() -> Double {
            let u1 = max(next(), 1e-7)
            let u2 = next()
            return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
        }
    }

    private func luma(_ rgba: [Float16]) -> [Float] {
        let weights = ColorPrimaries.working.luminanceWeights
        let wr = Float(weights.x), wg = Float(weights.y), wb = Float(weights.z)
        var out = [Float](repeating: 0, count: rgba.count / 4)
        for i in 0..<out.count {
            let b = i * 4
            out[i] = wr * Float(rgba[b]) + wg * Float(rgba[b + 1]) + wb * Float(rgba[b + 2])
        }
        return out
    }

    private func run(_ rgba: [Float16], w: Int, h: Int) throws -> [Float] {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                            width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        let src = try XCTUnwrap(device.makeTexture(descriptor: desc))
        rgba.withUnsafeBytes { raw in
            src.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: raw.baseAddress!, bytesPerRow: w * 8)
        }
        var scratch = Scratch(device: device)
        func out(_ label: String) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                             width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .shared
            let t = try XCTUnwrap(device.makeTexture(descriptor: d))
            t.label = label
            return t
        }
        let base = try out("base")
        let result = try out("result")
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let cb = try XCTUnwrap(queue.makeCommandBuffer())
        try PostDenoise.encodeBase(cb: cb, source: src, destination: base, scratch: { label, ww, hh, fmt in
            try scratch.call(label, ww, hh, fmt)
        })
        try PostDenoise.mix(cb: cb, source: src, base: base, destination: result,
                            lumaNR: 100, chromaNR: 0)
        cb.commit()
        cb.waitUntilCompleted()
        var buf = [Float16](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { raw in
            result.getBytes(raw.baseAddress!, bytesPerRow: w * 8,
                            from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        return luma(buf)
    }

    /// Four vertical bands at y = 0.03, 0.09, 0.27, 0.81 with additive Gaussian noise
    /// sd = √(a·y + b). Returns luma retention (out/in first-difference std) per band.
    private func bandRetentions(a: Double, b: Double) throws -> [Double] {
        let w = 1024, h = 256
        let bands: [Double] = [0.03, 0.09, 0.27, 0.81]
        var rng = RNG(seed: 1)
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let base = bands[min(x / (w / 4), 3)]
                let sd = (a * base + b).squareRoot()
                let i = (y * w + x) * 4
                for c in 0..<3 {
                    rgba[i + c] = Float16(base + sd * rng.normal())
                }
                rgba[i + 3] = 1
            }
        }
        let srcLuma = luma(rgba)
        let outLuma = try run(rgba, w: w, h: h)

        func diffStd(_ luma: [Float], x0: Int, x1: Int) -> Double {
            var sum = 0.0, sumSq = 0.0
            var n = 0.0
            for y in 8..<(h - 8) {
                let row = y * w
                for x in x0..<x1 {
                    let d = Double(luma[row + x + 1] - luma[row + x])
                    sum += d; sumSq += d * d; n += 1
                }
            }
            let mean = sum / n
            return max(sumSq / n - mean * mean, 0).squareRoot()
        }

        var ratios: [Double] = []
        for k in 0..<4 {
            let x0 = k * (w / 4) + 4
            let x1 = (k + 1) * (w / 4) - 4
            let inS = diffStd(srcLuma, x0: x0, x1: x1)
            let outS = diffStd(outLuma, x0: x0, x1: x1)
            ratios.append(outS / max(inS, 1e-12))
        }
        let lo = ratios.min() ?? 0, hi = ratios.max() ?? 0
        print(String(format: "PROBE 657 bands a=%.1e b=%.1e retention %.3f / %.3f / %.3f / %.3f  max/min %.2f",
                     a, b, ratios[0], ratios[1], ratios[2], ratios[3], hi / max(lo, 1e-12)))
        return ratios
    }

    func testPoissonGaussianNoiseIsReducedEvenlyAcrossBrightness() throws {
        let ratios = try bandRetentions(a: 4e-4, b: 1e-6)
        for (i, r) in ratios.enumerated() {
            XCTAssertGreaterThanOrEqual(r, 0.45,
                                        "657: band \(i) retention \(r) below 0.45 (bilateral takeover)")
            XCTAssertLessThanOrEqual(r, 0.68,
                                     "657: band \(i) retention \(r) above 0.68 (shot noise kept as texture)")
        }
        let lo = ratios.min() ?? 0, hi = ratios.max() ?? 0
        XCTAssertLessThanOrEqual(hi / max(lo, 1e-12), 1.25,
                                 "657: brightness bands must be denoised evenly (max/min ≤ 1.25)")
    }

    func testHomoscedasticNoiseStaysMatchedToCalibration() throws {
        let ratios = try bandRetentions(a: 0, b: 1e-4)
        for (i, r) in ratios.enumerated() {
            XCTAssertGreaterThanOrEqual(r, 0.50,
                                        "657: uniform-noise band \(i) retention \(r) below 0.50")
            XCTAssertLessThanOrEqual(r, 0.68,
                                     "657: uniform-noise band \(i) retention \(r) above 0.68")
        }
        let lo = ratios.min() ?? 0, hi = ratios.max() ?? 0
        XCTAssertLessThanOrEqual(hi / max(lo, 1e-12), 1.05,
                                 "657: uniform noise must keep the old calibration (max/min ≤ 1.05)")
    }

    func testBrightTextureSurvives() throws {
        let w = 512, h = 384
        var rng = RNG(seed: 1)
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let parity = (x / 4 + y / 4) & 1
                let base = 0.60 + (parity == 0 ? 0.05 : -0.05)
                let sd = (4e-4 * base + 1e-6).squareRoot()
                let i = (y * w + x) * 4
                for c in 0..<3 {
                    rgba[i + c] = Float16(base + sd * rng.normal())
                }
                rgba[i + 3] = 1
            }
        }
        let srcLuma = luma(rgba)
        let outLuma = try run(rgba, w: w, h: h)

        func laplacianRMS(_ luma: [Float]) -> Double {
            func at(_ x: Int, _ y: Int) -> Double {
                Double(luma[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)])
            }
            var sum = 0.0
            var n = 0.0
            for y in 16..<(h - 16) {
                for x in 16..<(w - 16) {
                    let d = at(x, y) - 0.25 * (at(x - 1, y) + at(x + 1, y) + at(x, y - 1) + at(x, y + 1))
                    sum += d * d
                    n += 1
                }
            }
            return (sum / n).squareRoot()
        }

        let ratio = laplacianRMS(outLuma) / max(laplacianRMS(srcLuma), 1e-12)
        print(String(format: "PROBE 657 bright checker Laplacian RMS out/in %.3f", ratio))
        XCTAssertGreaterThanOrEqual(ratio, 0.60,
                                    "657: 4-px bright checker texture must survive (Laplacian RMS ≥ 0.60)")
    }
}
