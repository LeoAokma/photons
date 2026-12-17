import XCTest
import PhotonsCore
@testable import PhotonsExport

/// 647 — output sharpening covers the HDR `linear` companion as well as the display-referred `rgba`.
final class ExportSharpeningHDR647Tests: XCTestCase {

    // MARK: - fixtures

    private func makeImage(width: Int, height: Int,
                           display: (Int, Int) -> Double,
                           linear: (Int, Int) -> Double? = { _, _ in nil }) -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        var linearRGBA: [Float16]? = nil
        if linear(0, 0) != nil {
            linearRGBA = [Float16](repeating: 0, count: width * height * 4)
        }
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let d = Float16(display(x, y))
                rgba[o] = d
                rgba[o + 1] = d
                rgba[o + 2] = d
                rgba[o + 3] = 1
                if var l = linearRGBA, let v = linear(x, y) {
                    let lv = Float16(v)
                    l[o] = lv
                    l[o + 1] = lv
                    l[o + 2] = lv
                    l[o + 3] = 1
                    linearRGBA = l
                }
            }
        }
        let companion = linearRGBA.map {
            LinearPixels(width: width, height: height, rgba: $0, primaries: .displayP3)
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 10, linear: companion)
    }

    private func linearValue(_ pixels: LinearPixels, x: Int, y: Int, c: Int) -> Double {
        Double(pixels.rgba[(y * pixels.width + x) * 4 + c])
    }

    private func maxAbsDiffLinear(_ a: LinearPixels, _ b: LinearPixels) -> Double {
        var maxDiff = 0.0
        for i in 0..<a.rgba.count {
            maxDiff = max(maxDiff, abs(Double(a.rgba[i]) - Double(b.rgba[i])))
        }
        return maxDiff
    }

    // MARK: - 1. identity

    func testIdentityLeavesRgbaAndLinearUntouched() {
        let w = 32, h = 16
        let image = makeImage(width: w, height: h,
                              display: { x, _ in x < 16 ? 0.2 : 0.8 },
                              linear: { x, _ in x < 16 ? 0.5 : 2.0 })
        let out = ExportSharpening.apply(image, .identity)
        for i in 0..<image.rgba.count {
            XCTAssertEqual(out.rgba[i].bitPattern, image.rgba[i].bitPattern, "rgba[\(i)]")
        }
        let inLinear = image.linear!
        let outLinear = out.linear!
        XCTAssertEqual(outLinear.rgba.count, inLinear.rgba.count)
        for i in 0..<inLinear.rgba.count {
            XCTAssertEqual(outLinear.rgba[i].bitPattern, inLinear.rgba[i].bitPattern,
                           "linear[\(i)]")
        }
        XCTAssertEqual(out.primaries, image.primaries)
        XCTAssertEqual(out.bitDepth, image.bitDepth)
        print("647.1 identity · \(out.rgba.count) rgba + \(outLinear.rgba.count) linear halfs "
              + "bit-identical")
    }

    // MARK: - 2. rgba result independent of linear companion, linear is sharpened

    func testRgbaResultUnaffectedByLinearCompanion() {
        let w = 32, h = 16
        let sharpening = OutputSharpening(amount: 100, radius: 1.0, masking: 0)
        let base = makeImage(width: w, height: h,
                             display: { x, _ in x < 16 ? 0.2 : 0.8 })
        let L = LinearPixels(width: w, height: h,
                             rgba: {
                                 var px = [Float16](repeating: 0, count: w * h * 4)
                                 for y in 0..<h {
                                     for x in 0..<w {
                                         let o = (y * w + x) * 4
                                         let v = Float16(x < 16 ? 0.5 : 2.0)
                                         px[o] = v
                                         px[o + 1] = v
                                         px[o + 2] = v
                                         px[o + 3] = 1
                                     }
                                 }
                                 return px
                             }(),
                             primaries: .displayP3)
        let withLinear = base.withLinear(L)
        let withoutLinear = base.withLinear(nil)
        let outWith = ExportSharpening.apply(withLinear, sharpening)
        let outWithout = ExportSharpening.apply(withoutLinear, sharpening)

        XCTAssertEqual(outWith.rgba.count, outWithout.rgba.count)
        for i in 0..<outWith.rgba.count {
            XCTAssertEqual(outWith.rgba[i].bitPattern, outWithout.rgba[i].bitPattern,
                           "rgba[\(i)]")
        }
        let outLinear = outWith.linear
        XCTAssertNotNil(outLinear)
        if let outLinear {
            XCTAssertGreaterThan(maxAbsDiffLinear(outLinear, L), 0.01,
                                 "linear companion must be sharpened")
        }
        print("647.2 rgba bit-identical with/without linear companion · linear max|Δ| "
              + String(format: "%.6f", maxAbsDiffLinear(outLinear!, L)))
    }

    // MARK: - 3. linear edge overshoot above 1/2.0 allowed (no upper clamp)

    func testLinearUnsharpEdgeOvershootAllowed() {
        let w = 32, h = 16
        let image = makeImage(width: w, height: h,
                              display: { x, _ in x < 16 ? 0.2 : 0.8 },
                              linear: { x, _ in x < 16 ? 0.5 : 2.0 })
        let out = ExportSharpening.apply(image,
                                         OutputSharpening(amount: 100, radius: 1.0, masking: 0))
        let outLinear = out.linear!
        let inLinear = image.linear!

        let x14 = linearValue(outLinear, x: 14, y: 8, c: 0)
        let x16 = linearValue(outLinear, x: 16, y: 8, c: 0)
        print(String(format: "647.3 edge · x=14 %.6f (< 0.5) · x=16 %.6f (> 2.0)",
                     x14, x16))
        XCTAssertLessThan(x14, 0.5, "inner-left edge must be pushed below 0.5")
        XCTAssertGreaterThan(x16, 2.0 + 1e-3,
                             "inner-right edge must overshoot above 2.0 (no upper clamp)")

        var maxFar = 0.0
        var minValue = Double.infinity
        var alphaBad = 0
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    let v = linearValue(outLinear, x: x, y: y, c: c)
                    minValue = min(minValue, v)
                    if x < 10 || x > 22 {
                        maxFar = max(maxFar,
                                     abs(v - linearValue(inLinear, x: x, y: y, c: c)))
                    }
                }
                if outLinear.rgba[(y * w + x) * 4 + 3] != 1 {
                    alphaBad += 1
                }
            }
        }
        var line = "647.3 row y=8 x=12…19 R:"
        for x in 12...19 {
            line += String(format: " %.6f", linearValue(outLinear, x: x, y: 8, c: 0))
        }
        print(line)
        print(String(format: "647.3 far max|Δ| %.8f · min %.6f · alphaBad %d",
                     maxFar, minValue, alphaBad))
        XCTAssertLessThanOrEqual(maxFar, 1e-5, "pixels far from the edge must be untouched")
        XCTAssertGreaterThanOrEqual(minValue, 0, "all linear values must be >= 0")
        XCTAssertEqual(alphaBad, 0, "alpha must stay 1")
        XCTAssertEqual(outLinear.width, inLinear.width)
        XCTAssertEqual(outLinear.height, inLinear.height)
        XCTAssertEqual(outLinear.primaries, inLinear.primaries)
    }

    // MARK: - 4. masking suppresses low contrast in linear, keeps real edges

    func testMaskingOnLinearSuppressesLowContrast() {
        let w = 32, h = 16
        let low = makeImage(width: w, height: h,
                            display: { _, _ in 0.5 },
                            linear: { x, _ in x < 16 ? 0.498 : 0.502 })
        let lowLinear = low.linear!
        let noMask = ExportSharpening.apply(low,
                                            OutputSharpening(amount: 100, radius: 1.0,
                                                             masking: 0)).linear!
        let masked = ExportSharpening.apply(low,
                                            OutputSharpening(amount: 100, radius: 1.0,
                                                             masking: 100)).linear!
        let d0 = maxAbsDiffLinear(lowLinear, noMask)
        let d100 = maxAbsDiffLinear(lowLinear, masked)
        print(String(format: "647.4 low-contrast linear max|Δ| masking0 %.8f · masking100 %.8f",
                     d0, d100))
        XCTAssertGreaterThan(d0, 0)
        XCTAssertTrue(d100 < 0.25 * d0 || d100 < 1e-4,
                      "masking 100 must suppress low contrast in linear: \(d100) vs \(d0)")

        let hard = makeImage(width: w, height: h,
                             display: { x, _ in x < 16 ? 0.2 : 0.8 },
                             linear: { x, _ in x < 16 ? 0.5 : 2.0 })
        let hardLinear = hard.linear!
        let hardMasked = ExportSharpening.apply(hard,
                                                OutputSharpening(amount: 100, radius: 1.0,
                                                                 masking: 100)).linear!
        let dHard = maxAbsDiffLinear(hardLinear, hardMasked)
        print(String(format: "647.4 hard-edge linear masking100 max|Δ| %.8f", dHard))
        XCTAssertGreaterThan(dHard, 0.01, "masking must not turn off a real linear edge")
    }
}
