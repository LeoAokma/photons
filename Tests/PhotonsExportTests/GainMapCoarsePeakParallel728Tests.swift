import XCTest
import PhotonsCore
@testable import PhotonsExport

/// 728 — `GainMapHEIC.coarsePeak(of:block:)` runs block-row-parallel; the result must stay
/// bit-identical to the serial block scan and include the last block row.
final class GainMapCoarsePeakParallel728Tests: XCTestCase {

    private func serialReference(_ image: LinearPixels, block: Int = 3) -> Double {
        let w = image.width, h = image.height
        let b = max(1, block)
        var peak: Float = 0
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                var r: Float = 0, g: Float = 0, bl: Float = 0
                var n: Float = 0
                for yy in y..<min(y + b, h) {
                    for xx in x..<min(x + b, w) {
                        let o = (yy * w + xx) * 4
                        r += Float(image.rgba[o]); g += Float(image.rgba[o + 1])
                        bl += Float(image.rgba[o + 2]); n += 1
                    }
                }
                if n > 0 { peak = max(peak, max(r / n, max(g / n, bl / n))) }
                x += b
            }
            y += b
        }
        return Double(peak)
    }

    func testCoarsePeakMatchesSerialReference() {
        let w = 130, h = 77
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                rgba[o] = Float16(0.2)
                rgba[o + 1] = Float16(0.2)
                rgba[o + 2] = Float16(0.2)
                rgba[o + 3] = Float16(1)
            }
        }
        // Hotspot only in the last block row (h=77, b=3 -> block rows 0...25, last starts at y=75).
        let hot = (76 * w + 17) * 4
        rgba[hot + 1] = Float16(2.75)
        let image = LinearPixels(width: w, height: h, rgba: rgba, primaries: .sRGB)

        let ref = serialReference(image)
        let a = GainMapHEIC.coarsePeak(of: image, block: 3)
        let b = GainMapHEIC.coarsePeak(of: image, block: 3)
        XCTAssertEqual(a, Double(ref))
        XCTAssertEqual(a, b)
        XCTAssertGreaterThan(a, 0.5)
        XCTAssertEqual(GainMapHEIC.coarsePeak(of: image, block: 1), GainMapHEIC.peak(of: image))
    }

    func testEmptyZeroAndOneBlock() {
        let one = LinearPixels(width: 1, height: 1,
                               rgba: [Float16(0.5), Float16(0.5), Float16(0.5), 1],
                               primaries: .sRGB)
        XCTAssertEqual(GainMapHEIC.coarsePeak(of: one, block: 1), 0.5)
        let empty = LinearPixels(width: 0, height: 0, rgba: [], primaries: .sRGB)
        XCTAssertEqual(GainMapHEIC.coarsePeak(of: empty), 0.0)
    }
}
