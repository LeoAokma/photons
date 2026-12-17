import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 644 — resampling option (`area` default / `lanczos3` Lanczos-3) and its preset field.
final class ExportResample644Tests: XCTestCase {

    // MARK: - fixtures

    private func gradientImage(width: Int = 64, height: Int = 48) -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                rgba[o] = Float16(Double(x) / Double(max(1, width - 1)))
                rgba[o + 1] = Float16(Double(y) / Double(max(1, height - 1)))
                rgba[o + 2] = Float16((Double(x) + Double(y)) / Double(width + height - 2))
                rgba[o + 3] = Float16(1)
            }
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 8)
    }

    private func image(width: Int, height: Int, pixel: (Int, Int, Int) -> Double) -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                for c in 0..<4 { rgba[o + c] = Float16(pixel(x, y, c)) }
            }
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 8)
    }

    // MARK: - 1. preset field

    func testAreaDefaultAndPresetKeyOnlyWhenNonDefault() throws {
        var preset = ExportPreset(format: .jpeg)
        XCTAssertEqual(preset.resampling, .area)
        let defaultJSON = String(decoding: try preset.data(), as: UTF8.self)
        XCTAssertFalse(defaultJSON.contains("resampling"),
                       "default preset must not write the resampling key")

        preset.resampling = .lanczos3
        let data = try preset.data()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"resampling\""))
        XCTAssertTrue(text.contains("lanczos3"))
        let decoded = try JSONDecoder().decode(ExportPreset.self, from: data)
        XCTAssertEqual(decoded, preset)
        XCTAssertEqual(decoded.resampling, .lanczos3)

        let oldJSON = #"{"format":"jpeg"}"#
        let old = try JSONDecoder().decode(ExportPreset.self, from: Data(oldJSON.utf8))
        XCTAssertEqual(old.resampling, .area)

        // display names match the spec vocabulary
        XCTAssertEqual(ExportResampling.area.displayName, "面积平均")
        XCTAssertEqual(ExportResampling.lanczos3.displayName, "Lanczos 3")
    }

    // MARK: - 2. size + area unchanged

    func testAreaAndLanczos3AgreeOnSizeAndReturnAreaUnchanged() {
        let image = gradientImage()
        let implicit = DisplayResample.fitLongEdge(image, to: 32, allowUpscale: false)
        let explicit = DisplayResample.fitLongEdge(image, to: 32, allowUpscale: false,
                                                   method: .area)
        XCTAssertEqual(implicit.width, explicit.width)
        XCTAssertEqual(implicit.height, explicit.height)
        XCTAssertEqual(implicit.rgba.count, explicit.rgba.count)
        for i in 0..<implicit.rgba.count {
            XCTAssertEqual(implicit.rgba[i].bitPattern, explicit.rgba[i].bitPattern,
                           "rgba[\(i)]")
        }

        let lanczos = DisplayResample.fitLongEdge(image, to: 32, allowUpscale: false,
                                                  method: .lanczos3)
        XCTAssertEqual(lanczos.width, explicit.width)
        XCTAssertEqual(lanczos.height, explicit.height)
        XCTAssertEqual(lanczos.primaries, image.primaries)
        XCTAssertEqual(lanczos.bitDepth, image.bitDepth)
        XCTAssertNil(lanczos.linear)

        // no-upscale targets above the current long edge return the original pixels unchanged
        let areaUp = DisplayResample.fitLongEdge(image, to: 100, allowUpscale: false,
                                                 method: .area)
        let lanczosUp = DisplayResample.fitLongEdge(image, to: 100, allowUpscale: false,
                                                    method: .lanczos3)
        XCTAssertEqual(areaUp.width, image.width)
        XCTAssertEqual(areaUp.height, image.height)
        XCTAssertEqual(lanczosUp.width, image.width)
        XCTAssertEqual(lanczosUp.height, image.height)
        for i in 0..<image.rgba.count {
            XCTAssertEqual(areaUp.rgba[i].bitPattern, image.rgba[i].bitPattern)
            XCTAssertEqual(lanczosUp.rgba[i].bitPattern, image.rgba[i].bitPattern)
        }
    }

    // MARK: - 3. independent 1-D reference kernel

    private static func referenceKernel(_ x: Double) -> Double {
        if x == 0 { return 1 }
        let ax = abs(x)
        if ax >= 3 { return 0 }
        let px = Double.pi * x
        return (sin(px) / px) * (sin(px / 3) / (px / 3))
    }

    private static func referenceRow(_ row: [Double], outWidth: Int) -> [Double] {
        let srcSize = row.count
        var out = [Double](repeating: 0, count: outWidth)
        for dst in 0..<outWidth {
            let center = (Double(dst) + 0.5) * Double(srcSize) / Double(outWidth) - 0.5
            var acc = 0.0
            var weightSum = 0.0
            for i in -8..<(srcSize + 8) {
                let w = referenceKernel(Double(i) - center)
                if w == 0 { continue }
                let clamped = min(max(i, 0), srcSize - 1)
                acc += row[clamped] * w
                weightSum += w
            }
            let v = acc / weightSum
            out[dst] = min(max(v, 0), 1)
        }
        return out
    }

    func testLanczos3MatchesReferenceKernelOn1DRow() {
        // 16×1 row: first 8 pixels 0, last 8 pixels 1; shrink to width 8.
        let source = image(width: 16, height: 1) { x, _, c in
            c == 3 ? 1.0 : (x < 8 ? 0.0 : 1.0)
        }
        let lanczos = DisplayResample.fitLongEdge(source, to: 8, allowUpscale: false,
                                                  method: .lanczos3)
        XCTAssertEqual(lanczos.width, 8)
        XCTAssertEqual(lanczos.height, 1)

        let row = (0..<16).map { Double(source.rgba[$0 * 4]) }
        let expected = Self.referenceRow(row, outWidth: 8)
        var maxDiff = 0.0
        for x in 0..<8 {
            let actual = Double(lanczos.rgba[x * 4])
            maxDiff = max(maxDiff, abs(actual - expected[x]))
            XCTAssertLessThanOrEqual(abs(actual - expected[x]), 2e-3,
                                     "x=\(x) actual \(actual) expected \(expected[x])")
        }
        print(String(format: "644.3 lanczos3 step max|Δ| = %.5f", maxDiff))
        let actualLine = (0..<8).map { String(format: "%.4f", Double(lanczos.rgba[$0 * 4])) }
            .joined(separator: " ")
        let expectedLine = expected.map { String(format: "%.4f", $0) }.joined(separator: " ")
        print("644.3 actual:   \(actualLine)")
        print("644.3 expected: \(expectedLine)")

        // The step edge is aligned with the 2× lattice, so clamping makes both kernels land on
        // exactly 0/1 there; compare on an impulse row to prove area and lanczos3 are distinct
        // (area splits the 1.0 over the two-pixel cell → 0.5; Lanczos weights the closer tap more).
        let impulseSource = image(width: 16, height: 1) { x, _, c in
            c == 3 ? 1.0 : (x == 7 ? 1.0 : 0.0)
        }
        let area = DisplayResample.fitLongEdge(impulseSource, to: 8, allowUpscale: false,
                                               method: .area)
        let impulseLanczos = DisplayResample.fitLongEdge(impulseSource, to: 8, allowUpscale: false,
                                                         method: .lanczos3)
        var maxAreaDiff = 0.0
        for x in 0..<8 {
            let a = Double(area.rgba[x * 4])
            let l = Double(impulseLanczos.rgba[x * 4])
            maxAreaDiff = max(maxAreaDiff, abs(a - l))
        }
        print(String(format: "644.3 impulse area vs lanczos3 max|Δ| = %.4f", maxAreaDiff))
        XCTAssertGreaterThan(maxAreaDiff, 0.05,
                             "area and lanczos3 must not be the same implementation")

        // The same impulse against the independent 3-lobe reference: the aligned step saturates at
        // 0/1, so this non-aligned probe is what catches a wrong kernel aperture or mapping.
        let impulseRow = (0..<16).map { Double(impulseSource.rgba[$0 * 4]) }
        let impulseExpected = Self.referenceRow(impulseRow, outWidth: 8)
        for x in 0..<8 {
            let actual = Double(impulseLanczos.rgba[x * 4])
            XCTAssertLessThanOrEqual(abs(actual - impulseExpected[x]), 2e-3,
                                     "impulse x=\(x) actual \(actual) expected \(impulseExpected[x])")
        }
    }

    // MARK: - 4. amplitude (optional)

    func testLanczos3IsSharperThanAreaOnCheckerboard() {
        let source = image(width: 16, height: 16) { x, y, c in
            c == 3 ? 1.0 : Double((x + y) % 2)
        }
        func range(_ img: DisplayImage) -> Double {
            var lo = Double.greatestFiniteMagnitude
            var hi = -Double.greatestFiniteMagnitude
            for y in 0..<img.height {
                for x in 0..<img.width {
                    let v = Double(img.rgba[(y * img.width + x) * 4])
                    lo = min(lo, v)
                    hi = max(hi, v)
                }
            }
            return hi - lo
        }
        let area = DisplayResample.fitLongEdge(source, to: 8, allowUpscale: false,
                                               method: .area)
        let lanczos = DisplayResample.fitLongEdge(source, to: 8, allowUpscale: false,
                                                  method: .lanczos3)
        let areaRange = range(area)
        let lanczosRange = range(lanczos)
        print(String(format: "644.4 checkerboard range · area %.4f · lanczos3 %.4f",
                     areaRange, lanczosRange))
        XCTAssertLessThan(areaRange, 0.1)
        // Measured: area is flat 0.5 (range 0); Lanczos3 edge clamping leaves a measurable
        // amplitude difference. Threshold set from the measured run (kept loose enough for
        // Float16 rounding).
        XCTAssertGreaterThan(lanczosRange, 0.01)
    }
}
