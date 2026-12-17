import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 654 — output sharpening's horizontal, vertical and merge passes run per-row in parallel and
/// must stay bit-identical to the serial 641/647 implementation.
final class ExportSharpeningParallel654Tests: XCTestCase {

    // MARK: - fixtures

    private struct LCG {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
    }

    private func makeImage(width: Int, height: Int,
                           display: (Int, Int, Int) -> Double,
                           linear: ((Int, Int, Int) -> Double)? = nil) -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        var linearRGBA: [Float16]? = linear == nil
            ? nil : [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                for c in 0..<3 {
                    rgba[o + c] = Float16(display(x, y, c))
                    if let linear {
                        linearRGBA?[o + c] = Float16(linear(x, y, c))
                    }
                }
                rgba[o + 3] = Float16(1)
                if linearRGBA != nil { linearRGBA?[o + 3] = Float16(1) }
            }
        }
        let companion = linearRGBA.map {
            LinearPixels(width: width, height: height, rgba: $0, primaries: .displayP3)
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 10, linear: companion)
    }

    private func maxAbsDiff(_ a: [Float16], _ b: [Float16]) -> Double {
        var maxDiff = 0.0
        for i in 0..<a.count {
            maxDiff = max(maxDiff, abs(Double(a[i]) - Double(b[i])))
        }
        return maxDiff
    }

    // MARK: - independent serial reference (641/647 formulas)

    private func serialReference(_ image: DisplayImage,
                                 amount: Double, radius: Double, masking: Double) -> DisplayImage {
        let w = image.width, h = image.height
        let pixelCount = w * h
        let gain = amount / 100
        let threshold = masking > 0 ? 0.02 + (masking / 100) * 0.30 : 0

        let support = max(1, Int(ceil(3 * radius)))
        var kernel = [Double](repeating: 0, count: 2 * support + 1)
        var wet = 0.0
        for d in -support...support {
            let v = exp(-0.5 * Double(d * d) / (radius * radius))
            kernel[d + support] = v
            wet += v
        }
        for i in kernel.indices { kernel[i] /= wet }

        func blur(_ rgba: [Float16]) -> [Float] {
            var src = [Float](repeating: 0, count: pixelCount * 3)
            var tmp = [Float](repeating: 0, count: pixelCount * 3)
            for i in 0..<pixelCount {
                let o = i * 4, t = i * 3
                src[t] = Float(rgba[o])
                src[t + 1] = Float(rgba[o + 1])
                src[t + 2] = Float(rgba[o + 2])
            }
            for y in 0..<h {
                let row = y * w
                for x in 0..<w {
                    var r = 0.0, g = 0.0, b = 0.0
                    for k in -support...support {
                        let sx = min(max(x + k, 0), w - 1)
                        let t = (row + sx) * 3
                        let weight = kernel[k + support]
                        r += Double(src[t]) * weight
                        g += Double(src[t + 1]) * weight
                        b += Double(src[t + 2]) * weight
                    }
                    let t = (row + x) * 3
                    tmp[t] = Float(r)
                    tmp[t + 1] = Float(g)
                    tmp[t + 2] = Float(b)
                }
            }
            for y in 0..<h {
                let row = y * w
                for x in 0..<w {
                    var r = 0.0, g = 0.0, b = 0.0
                    for k in -support...support {
                        let sy = min(max(y + k, 0), h - 1)
                        let t = (sy * w + x) * 3
                        let weight = kernel[k + support]
                        r += Double(tmp[t]) * weight
                        g += Double(tmp[t + 1]) * weight
                        b += Double(tmp[t + 2]) * weight
                    }
                    let t = (row + x) * 3
                    src[t] = Float(r)
                    src[t + 1] = Float(g)
                    src[t + 2] = Float(b)
                }
            }
            return src
        }

        let rgba = image.rgba
        let blurredDisplay = blur(rgba)
        var out = [Float16](repeating: 0, count: pixelCount * 4)
        for i in 0..<pixelCount {
            let o = i * 4, t = i * 3
            let pr = Double(rgba[o]), pg = Double(rgba[o + 1]), pb = Double(rgba[o + 2])
            let br = Double(blurredDisplay[t]), bg = Double(blurredDisplay[t + 1]),
                bb = Double(blurredDisplay[t + 2])
            var weight = 1.0
            if masking > 0 {
                let luma = 0.2126 * pr + 0.7152 * pg + 0.0722 * pb
                let lumaBlurred = 0.2126 * br + 0.7152 * bg + 0.0722 * bb
                weight = min(1.0, abs(luma - lumaBlurred) / threshold)
            }
            let k = gain * weight
            out[o] = Float16(min(max(pr + k * (pr - br), 0), 1))
            out[o + 1] = Float16(min(max(pg + k * (pg - bg), 0), 1))
            out[o + 2] = Float16(min(max(pb + k * (pb - bb), 0), 1))
            out[o + 3] = rgba[o + 3]
        }

        var outLinear: LinearPixels? = nil
        if let linear = image.linear, linear.rgba.count == pixelCount * 4 {
            let lrgba = linear.rgba
            let blurredLinear = blur(lrgba)
            var lout = [Float16](repeating: 0, count: pixelCount * 4)
            for i in 0..<pixelCount {
                let o = i * 4, t = i * 3
                let pr = Double(lrgba[o]), pg = Double(lrgba[o + 1]), pb = Double(lrgba[o + 2])
                let br = Double(blurredLinear[t]), bg = Double(blurredLinear[t + 1]),
                    bb = Double(blurredLinear[t + 2])
                var weight = 1.0
                if masking > 0 {
                    let mean = (pr + pg + pb) / 3
                    let meanBlurred = (br + bg + bb) / 3
                    weight = min(1.0, max(0.0, abs(mean - meanBlurred) / threshold))
                }
                let k = gain * weight
                lout[o] = Float16(max(pr + k * (pr - br), 0))
                lout[o + 1] = Float16(max(pg + k * (pg - bg), 0))
                lout[o + 2] = Float16(max(pb + k * (pb - bb), 0))
                lout[o + 3] = lrgba[o + 3]
            }
            outLinear = LinearPixels(width: w, height: h, rgba: lout, primaries: linear.primaries)
        }
        return DisplayImage(width: w, height: h, rgba: out,
                            primaries: image.primaries, bitDepth: image.bitDepth,
                            linear: outLinear)
    }

    // MARK: - 1. determinism across repeated runs

    func testDeterministicBitIdenticalAcrossRuns() {
        let w = 256, h = 128
        var rng = LCG(state: 0x5EED_0654_1234_ABCD)
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        var linear = [Float16](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let o = i * 4
            for c in 0..<3 {
                rgba[o + c] = Float16(rng.next())
                linear[o + c] = Float16(rng.next() * 2)
            }
            rgba[o + 3] = Float16(1)
            linear[o + 3] = Float16(1)
        }
        let image = DisplayImage(width: w, height: h, rgba: rgba,
                                 primaries: .displayP3, bitDepth: 10,
                                 linear: LinearPixels(width: w, height: h, rgba: linear,
                                                      primaries: .displayP3))
        let sharpening = OutputSharpening(amount: 80, radius: 1.5, masking: 30)
        let run1 = ExportSharpening.apply(image, sharpening)
        let run2 = ExportSharpening.apply(image, sharpening)

        XCTAssertEqual(run1.rgba.count, run2.rgba.count)
        for i in 0..<run1.rgba.count {
            XCTAssertEqual(run1.rgba[i].bitPattern, run2.rgba[i].bitPattern, "rgba[\(i)]")
        }
        let l1 = run1.linear!.rgba, l2 = run2.linear!.rgba
        XCTAssertEqual(l1.count, l2.count)
        for i in 0..<l1.count {
            XCTAssertEqual(l1[i].bitPattern, l2[i].bitPattern, "linear[\(i)]")
        }
        print("654.1 deterministic · \(run1.rgba.count) rgba + \(l1.count) linear halfs bit-identical across 2 runs")
    }

    // MARK: - 2. matches serial reference on small fixture

    func testMatchesSerialReferenceOnSmallFixture() {
        let w = 24, h = 12
        var rng = LCG(state: 0x0654_0000_DEAD_BEEF)
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        var linear = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let edge = x < 12 ? 0.2 : 0.8
                let ledge = x < 12 ? 0.5 : 2.0
                for c in 0..<3 {
                    let noise = (rng.next() - 0.5) * 0.12
                    rgba[o + c] = Float16(min(max(edge + noise, 0), 1))
                    let lnoise = (rng.next() - 0.5) * 0.3
                    linear[o + c] = Float16(max(ledge + lnoise, 0))
                }
                rgba[o + 3] = Float16(1)
                linear[o + 3] = Float16(1)
            }
        }
        let image = DisplayImage(width: w, height: h, rgba: rgba,
                                 primaries: .displayP3, bitDepth: 10,
                                 linear: LinearPixels(width: w, height: h, rgba: linear,
                                                      primaries: .displayP3))
        let amount = 80.0, radius = 1.5, masking = 30.0
        let out = ExportSharpening.apply(
            image, OutputSharpening(amount: amount, radius: radius, masking: masking))
        let ref = serialReference(image, amount: amount, radius: radius, masking: masking)

        let rgbaMax = maxAbsDiff(out.rgba, ref.rgba)
        let linMax = maxAbsDiff(out.linear!.rgba, ref.linear!.rgba)
        print(String(format: "654.2 serial reference · rgba max|Δ| %.8f · linear max|Δ| %.8f",
                     rgbaMax, linMax))
        var rgbaBitsDiffer = 0
        for i in 0..<out.rgba.count where out.rgba[i].bitPattern != ref.rgba[i].bitPattern {
            rgbaBitsDiffer += 1
        }
        var linBitsDiffer = 0
        for i in 0..<out.linear!.rgba.count
        where out.linear!.rgba[i].bitPattern != ref.linear!.rgba[i].bitPattern {
            linBitsDiffer += 1
        }
        XCTAssertEqual(rgbaBitsDiffer, 0, "rgba must be bit-identical to serial reference (max|Δ| \(rgbaMax))")
        XCTAssertEqual(linBitsDiffer, 0, "linear must be bit-identical to serial reference (max|Δ| \(linMax))")
    }

    // MARK: - 3. large fixture edges / finiteness / timing

    func testLargeFixturePreservesEdgesAndIsFinite() {
        let w = 2048, h = 512
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        var linear = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let d = Float16(x < 1024 ? 0.2 : 0.8)
                let l = Float16(x < 1024 ? 0.5 : 2.0)
                rgba[o] = d; rgba[o + 1] = d; rgba[o + 2] = d; rgba[o + 3] = 0.75
                linear[o] = l; linear[o + 1] = l; linear[o + 2] = l; linear[o + 3] = 0.75
            }
        }
        let image = DisplayImage(width: w, height: h, rgba: rgba,
                                 primaries: .displayP3, bitDepth: 10,
                                 linear: LinearPixels(width: w, height: h, rgba: linear,
                                                      primaries: .displayP3))
        let start = Date()
        let out = ExportSharpening.apply(
            image, OutputSharpening(amount: 100, radius: 1.0, masking: 0))
        let elapsed = Date().timeIntervalSince(start)
        let outLinear = out.linear!

        func dVal(_ x: Int, _ y: Int, _ c: Int = 0) -> Double {
            Double(out.rgba[(y * w + x) * 4 + c])
        }
        func lVal(_ x: Int, _ y: Int, _ c: Int = 0) -> Double {
            Double(outLinear.rgba[(y * w + x) * 4 + c])
        }

        XCTAssertLessThan(dVal(1022, h / 2), 0.2, "left inner edge must be pushed below 0.2")
        XCTAssertGreaterThan(dVal(1024, h / 2), 0.8, "right inner edge must be pushed above 0.8")
        XCTAssertGreaterThan(lVal(1024, h / 2), 2.0, "linear right inner edge must overshoot above 2.0")

        var maxFarDisplay = 0.0
        var maxFarLinear = 0.0
        var minDisplay = Double.infinity
        var minLinear = Double.infinity
        var nonFinite = 0
        var alphaBad = 0
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                for c in 0..<3 {
                    let dv = Double(out.rgba[o + c])
                    let lv = Double(outLinear.rgba[o + c])
                    if !dv.isFinite || !lv.isFinite { nonFinite += 1 }
                    minDisplay = min(minDisplay, dv)
                    minLinear = min(minLinear, lv)
                    if x < 1024 - 16 || x >= 1024 + 16 {
                        maxFarDisplay = max(maxFarDisplay,
                                            abs(dv - Double(rgba[o + c])))
                        maxFarLinear = max(maxFarLinear,
                                           abs(lv - Double(linear[o + c])))
                    }
                }
                if out.rgba[o + 3].bitPattern != rgba[o + 3].bitPattern
                    || outLinear.rgba[o + 3].bitPattern != linear[o + 3].bitPattern {
                    alphaBad += 1
                }
            }
        }
        print(String(format: "654.3 large %dx%d · %.3f s · far display max|Δ| %.8f · far linear max|Δ| %.8f · min %.6f/%.6f · alphaBad %d",
                     w, h, elapsed, maxFarDisplay, maxFarLinear, minDisplay, minLinear, alphaBad))
        XCTAssertLessThanOrEqual(maxFarDisplay, 1e-6, "far pixels must be untouched")
        XCTAssertLessThanOrEqual(maxFarLinear, 1e-6, "far linear pixels must be untouched")
        XCTAssertEqual(nonFinite, 0, "all values must be finite")
        XCTAssertGreaterThanOrEqual(minDisplay, 0, "display values must be >= 0")
        XCTAssertGreaterThanOrEqual(minLinear, 0, "linear values must be >= 0")
        XCTAssertEqual(alphaBad, 0, "alpha must stay unchanged")
        XCTAssertEqual(out.primaries, image.primaries)
        XCTAssertEqual(out.bitDepth, image.bitDepth)
    }
}
