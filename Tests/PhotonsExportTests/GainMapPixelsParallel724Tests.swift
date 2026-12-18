import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 724 — `GainMapPixels.init` computes the full-resolution gain map row-parallel;
/// the result must stay deterministic and fill every row, including the last.
final class GainMapPixelsParallel724Tests: XCTestCase {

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

    func testIsoGainFullResDeterministicAndLastRowFilled() throws {
        let w = 16, h = 12
        let (sdr, linear) = fixture(width: w, height: h)

        let f1 = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: .iso, halfSize: false)
        let f2 = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: .iso, halfSize: false)

        XCTAssertEqual(f1.width, w)
        XCTAssertEqual(f1.height, h)
        XCTAssertEqual(f1.channels, 4)
        XCTAssertEqual(f1.data, f2.data, "repeated ISO gain-map construction is deterministic")

        XCTAssertEqual(f1.data.count, w * h * 4)
        let lastRow = f1.data.suffix(w * 4)
        var anyGain = false
        for i in stride(from: 0, to: lastRow.count, by: 4) {
            let r = lastRow[lastRow.startIndex + i + 1]
            let g = lastRow[lastRow.startIndex + i + 2]
            let b = lastRow[lastRow.startIndex + i + 3]
            if r != 0 || g != 0 || b != 0 { anyGain = true; break }
        }
        XCTAssertTrue(anyGain, "last row must contain non-zero gain bytes")
    }

    func testMonoAndAppleModesDeterministic() throws {
        let w = 16, h = 12
        let (sdr, linear) = fixture(width: w, height: h)

        for mode in [HDRExport.GainMap.mono, HDRExport.GainMap.apple] {
            let m1 = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: mode, halfSize: false)
            let m2 = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: mode, halfSize: false)
            XCTAssertEqual(m1.width, w, "\(mode) width")
            XCTAssertEqual(m1.height, h, "\(mode) height")
            XCTAssertEqual(m1.data, m2.data, "\(mode) deterministic")
        }
    }
}
