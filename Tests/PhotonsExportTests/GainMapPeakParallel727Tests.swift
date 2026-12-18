import XCTest
import PhotonsCore
@testable import PhotonsExport

/// 727 — `GainMapHEIC.peak(of:)` runs row-parallel; the result must stay bit-identical to the
/// serial scan and include the last row.
final class GainMapPeakParallel727Tests: XCTestCase {

    private func serialReference(_ image: LinearPixels) -> Double {
        var peak: Float = 0
        let n = image.width * image.height
        for i in 0..<n {
            let o = i * 4
            peak = max(peak, max(Float(image.rgba[o]), max(Float(image.rgba[o + 1]), Float(image.rgba[o + 2]))))
        }
        return Double(peak)
    }

    func testPeakMatchesSerialReferenceAndLastRowMax() {
        let w = 64, h = 33
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let v = Float(0.1 + 0.4 * Double(x) / Double(w - 1))
                rgba[o] = Float16(v)
                rgba[o + 1] = Float16(v)
                rgba[o + 2] = Float16(v)
                rgba[o + 3] = Float16(1)
            }
        }
        // Last-row hotspot in red.
        let hot = ((h - 1) * w + 17) * 4
        rgba[hot] = Float16(3.25)
        // Keep the other channels lower there.
        rgba[hot + 1] = Float16(0.5)
        rgba[hot + 2] = Float16(0.5)
        let image = LinearPixels(width: w, height: h, rgba: rgba, primaries: .sRGB)

        let ref = serialReference(image)
        let a = GainMapHEIC.peak(of: image)
        let b = GainMapHEIC.peak(of: image)
        XCTAssertEqual(a, ref)
        XCTAssertEqual(a, 3.25)
        XCTAssertEqual(a, b)
    }

    func testEmptyAndAllZero() {
        let empty = LinearPixels(width: 0, height: 0, rgba: [], primaries: .sRGB)
        XCTAssertEqual(GainMapHEIC.peak(of: empty), 0.0)
        let zero = LinearPixels(width: 1, height: 1, rgba: [0, 0, 0, 1], primaries: .sRGB)
        XCTAssertEqual(GainMapHEIC.peak(of: zero), 0.0)
        let half = LinearPixels(width: 1, height: 1,
                                rgba: [Float16(0.5), Float16(0.5), Float16(0.5), 1],
                                primaries: .sRGB)
        XCTAssertEqual(GainMapHEIC.peak(of: half), 0.5)
    }
}
