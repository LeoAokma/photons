import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 723 — `GainMapSizing.crop` copies each output row in parallel; output must stay
/// bit-identical to the serial row-copy reference for both `DisplayImage` and `LinearPixels`.
final class GainMapCropParallel723Tests: XCTestCase {

    private func serialCrop(_ src: [Float16], width: Int, height: Int,
                            dx: Int, dy: Int) -> [Float16] {
        let w = width - dx
        let h = height - dy
        var out = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            let from = y * width * 4
            let to = y * w * 4
            for i in 0..<(w * 4) { out[to + i] = src[from + i] }
        }
        return out
    }

    private func assertBitEqual(_ produced: [Float16], _ expected: [Float16],
                                _ label: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(produced.count, expected.count, "\(label): element count",
                       file: file, line: line)
        guard produced.count == expected.count else { return }
        for i in 0..<produced.count where produced[i] != expected[i] {
            XCTFail("\(label): mismatch at \(i) (got \(produced[i]), expected \(expected[i]))",
                    file: file, line: line)
            return
        }
    }

    private func fixture(width: Int, height: Int) -> [Float16] {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let fx = Double(x) / Double(width - 1)
                let fy = Double(y) / Double(height - 1)
                rgba[o] = Float16(fx + fy)
                rgba[o + 1] = Float16(fy * 0.5 + 0.25)
                rgba[o + 2] = Float16(fx * 1.5 - 0.1)
                rgba[o + 3] = Float16(1.0)
            }
        }
        return rgba
    }

    func testDisplayImageCropMatchesSerial() {
        let width = 300, height = 200
        let image = DisplayImage(width: width, height: height,
                                 rgba: fixture(width: width, height: height),
                                 primaries: .displayP3, bitDepth: 16)
        let crop = HalfSizeCrop(dx: 7, dy: 5)
        let cropped = GainMapSizing.crop(image, crop)
        XCTAssertEqual(cropped.width, 293)
        XCTAssertEqual(cropped.height, 195)
        let expected = serialCrop(image.rgba, width: width, height: height, dx: 7, dy: 5)
        assertBitEqual(cropped.rgba, expected, "DisplayImage crop vs serial")

        let again = GainMapSizing.crop(image, crop)
        XCTAssertEqual(cropped.rgba, again.rgba, "repeated DisplayImage crop deterministic")

        let none = GainMapSizing.crop(image, .none)
        XCTAssertEqual(none.width, width)
        XCTAssertEqual(none.height, height)
        assertBitEqual(none.rgba, image.rgba, "DisplayImage .none is identical")

        let zero = GainMapSizing.crop(image, HalfSizeCrop(dx: 0, dy: 0))
        XCTAssertEqual(zero.width, width)
        XCTAssertEqual(zero.height, height)
        assertBitEqual(zero.rgba, image.rgba, "DisplayImage dx=dy=0 is identical")
    }

    func testLinearPixelsCropMatchesSerial() {
        let width = 64, height = 48
        let pixels = LinearPixels(width: width, height: height,
                                  rgba: fixture(width: width, height: height),
                                  primaries: .displayP3)
        let crop = HalfSizeCrop(dx: 1, dy: 1)
        let cropped = GainMapSizing.crop(pixels, crop)
        XCTAssertEqual(cropped.width, 63)
        XCTAssertEqual(cropped.height, 47)
        let expected = serialCrop(pixels.rgba, width: width, height: height, dx: 1, dy: 1)
        assertBitEqual(cropped.rgba, expected, "LinearPixels crop vs serial")

        let again = GainMapSizing.crop(pixels, crop)
        XCTAssertEqual(cropped.rgba, again.rgba, "repeated LinearPixels crop deterministic")

        let none = GainMapSizing.crop(pixels, .none)
        XCTAssertEqual(none.width, width)
        XCTAssertEqual(none.height, height)
        assertBitEqual(none.rgba, pixels.rgba, "LinearPixels .none is identical")
    }
}
