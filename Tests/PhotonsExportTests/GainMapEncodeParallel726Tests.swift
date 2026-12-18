import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 726 — `GainMapPixels` byte encoding runs row-parallel;
/// the result must stay deterministic and fill every row, including the last.
final class GainMapEncodeParallel726Tests: XCTestCase {

    private func fixture(width: Int, height: Int) -> (sdr: DisplayImage, linear: LinearPixels) {
        var sdrRGBA = [Float16](repeating: 0, count: width * height * 4)
        var linearRGBA = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let fx = Double(x) / Double(width - 1)
                let fy = Double(y) / Double(height - 1)
                // SDR has bright and dark regions (encoded sRGB).
                sdrRGBA[o] = Float16(0.05 + 0.85 * fx)
                sdrRGBA[o + 1] = Float16(0.10 + 0.60 * fy)
                sdrRGBA[o + 2] = Float16(0.02 + 0.90 * (1 - fx))
                sdrRGBA[o + 3] = Float16(1.0)
                // Linear has super-white samples, including on the last row.
                linearRGBA[o] = Float16(0.15 + 2.5 * fx)
                linearRGBA[o + 1] = Float16(0.20 + 2.0 * fy)
                linearRGBA[o + 2] = Float16(0.10 + 1.5 * fx + 0.5 * fy)
                linearRGBA[o + 3] = Float16(1.0)
            }
        }
        let sdr = DisplayImage(width: width, height: height, rgba: sdrRGBA,
                               primaries: .displayP3, bitDepth: 16)
        let linear = LinearPixels(width: width, height: height, rgba: linearRGBA,
                                  primaries: .displayP3)
        return (sdr, linear)
    }

    func testIsoEncodeDeterministicAndLastRowFilled() throws {
        let w = 8, h = 6
        let (sdr, linear) = fixture(width: w, height: h)

        let f1 = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: .iso, halfSize: false)
        let f2 = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: .iso, halfSize: false)

        XCTAssertEqual(f1.data, f2.data, "repeated ISO gain-map encoding is deterministic")
        XCTAssertEqual(f1.data.count, w * h * 4)

        let lastRow = f1.data.suffix(w * 4)
        var hasNonZero = false
        var hasNonConstant = false
        var firstPixel: [UInt8]?
        for i in stride(from: 0, to: lastRow.count, by: 4) {
            let base = lastRow.startIndex + i
            let pixel = [lastRow[base], lastRow[base + 1], lastRow[base + 2], lastRow[base + 3]]
            if pixel[1] != 0 || pixel[2] != 0 || pixel[3] != 0 { hasNonZero = true }
            if let firstPixel {
                if pixel != firstPixel { hasNonConstant = true }
            } else {
                firstPixel = pixel
            }
        }
        XCTAssertTrue(hasNonZero, "last row must contain non-zero gain bytes")
        XCTAssertTrue(hasNonConstant, "last row gain bytes must not be constant")

        let h1 = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: .iso, halfSize: true)
        let h2 = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: .iso, halfSize: true)
        XCTAssertEqual(h1.data, h2.data, "repeated half-size ISO gain-map encoding is deterministic")
        XCTAssertEqual(h1.data.count, (w / 2) * (h / 2) * 4)
    }

    func testMonoEncodeDeterministic() throws {
        let w = 8, h = 6
        let (sdr, linear) = fixture(width: w, height: h)

        let m1 = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: .mono, halfSize: false)
        let m2 = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: .mono, halfSize: false)

        XCTAssertEqual(m1.data, m2.data, "repeated mono gain-map encoding is deterministic")
        XCTAssertEqual(m1.data.count, w * h)
    }
}
