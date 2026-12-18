import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 722 — the RGB de-interleaving prep loop in `ExportSharpening.apply` runs per-row in parallel
/// and must stay bit-identical to the serial prep + 641/647 reference.
final class ExportSharpeningPrep722Tests: XCTestCase {

    // MARK: - fixtures

    /// 257×129 fixture with negative, out-of-range and gradient samples (odd dimensions so rows
    /// differ in length/alignment).
    private func makeFixture(width w: Int = 257, height h: Int = 129) -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let gx = Double(x) / Double(w - 1)
                let gy = Double(y) / Double(h - 1)
                var r = -0.25 + 1.75 * gx
                var g = 1.25 * gy - 0.1
                var b = 0.5 * gx + 0.5 * gy
                if x < 8 && y < 8 {
                    r = -0.5
                    g = 1.5
                    b = -0.125
                } else if x >= w - 8 && y >= h - 8 {
                    r = 1.75
                    g = -0.25
                    b = 0.9 + 0.2 * gx
                } else if (x + y) % 17 == 0 {
                    r = -0.05
                    g = 1.1
                    b = 0.0
                }
                rgba[o] = Float16(r)
                rgba[o + 1] = Float16(g)
                rgba[o + 2] = Float16(b)
                rgba[o + 3] = Float16(1)
            }
        }
        return DisplayImage(width: w, height: h, rgba: rgba,
                            primaries: .displayP3, bitDepth: 10)
    }

    // MARK: - independent serial reference (serial prep + 641/647 formulas)

    private func serialReference(_ image: DisplayImage,
                                 amount: Double, radius: Double, masking: Double) -> [Float16] {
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

        let rgba = image.rgba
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

        var out = [Float16](repeating: 0, count: pixelCount * 4)
        for i in 0..<pixelCount {
            let o = i * 4, t = i * 3
            let pr = Double(rgba[o]), pg = Double(rgba[o + 1]), pb = Double(rgba[o + 2])
            let br = Double(src[t]), bg = Double(src[t + 1]), bb = Double(src[t + 2])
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
        return out
    }

    private func assertBitEqual(_ a: [Float16], _ b: [Float16],
                                _ message: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, message, file: file, line: line)
        var mismatches = 0
        var first = -1
        for i in 0..<min(a.count, b.count) where a[i].bitPattern != b[i].bitPattern {
            mismatches += 1
            if first < 0 { first = i }
        }
        XCTAssertEqual(mismatches, 0,
                       "\(message): \(mismatches) bit mismatches, first at \(first)",
                       file: file, line: line)
    }

    // MARK: - 1. parallel prep matches serial reference + determinism

    func testPrepParallelMatchesSerialReference() {
        let image = makeFixture()
        let amount = 65.0, radius = 1.2, masking = 30.0
        let sharpening = OutputSharpening(amount: amount, radius: radius, masking: masking)

        let out1 = ExportSharpening.apply(image, sharpening)
        let out2 = ExportSharpening.apply(image, sharpening)
        let ref = serialReference(image, amount: amount, radius: radius, masking: masking)

        XCTAssertEqual(out1.rgba.count, image.rgba.count)
        assertBitEqual(out1.rgba, ref, "parallel prep must match serial reference bit-for-bit")
        assertBitEqual(out1.rgba, out2.rgba, "repeated runs must be bit-identical")
        for i in 0..<out1.rgba.count where !out1.rgba[i].isFinite {
            XCTFail("non-finite output at \(i)")
            break
        }
        print("722.1 \(image.width)x\(image.height) · \(out1.rgba.count) halfs bit-identical to serial reference · 2 runs equal")
    }

    // MARK: - 2. masking 0 / amount 0

    func testMaskingZeroAndAmountZero() {
        let image = makeFixture(width: 131, height: 67)
        let maskedOut = ExportSharpening.apply(
            image, OutputSharpening(amount: 50, radius: 1.2, masking: 0))
        let ref = serialReference(image, amount: 50, radius: 1.2, masking: 0)

        assertBitEqual(maskedOut.rgba, ref, "masking 0 must match serial reference bit-for-bit")
        for v in maskedOut.rgba {
            XCTAssertTrue(v.isFinite, "masking 0 output must be finite")
        }

        let zeroOut = ExportSharpening.apply(
            image, OutputSharpening(amount: 0, radius: 1.2, masking: 30))
        assertBitEqual(zeroOut.rgba, image.rgba, "amount 0 must return input identity")
        XCTAssertNil(zeroOut.linear)
        XCTAssertEqual(zeroOut.width, image.width)
        XCTAssertEqual(zeroOut.height, image.height)
        XCTAssertEqual(zeroOut.primaries, image.primaries)
        XCTAssertEqual(zeroOut.bitDepth, image.bitDepth)
        print("722.2 masking0 finite + bit-identical (\(maskedOut.rgba.count) halfs) · amount0 identity")
    }
}
