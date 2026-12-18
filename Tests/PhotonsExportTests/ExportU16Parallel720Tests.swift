import XCTest
import Foundation
import CoreGraphics
import PhotonsCore
@testable import PhotonsExport

/// 720 — the 16/10-bit quantization loop runs per-row in parallel; output must stay
/// word-identical to the serial Float→UInt16 reference.
final class ExportU16Parallel720Tests: XCTestCase {

    private let width = 257
    private let height = 129

    /// 257×129 gradient/noise fixture including negative and over-range samples.
    private func fixture() -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let fx = Double(x) / Double(width - 1)
                let fy = Double(y) / Double(height - 1)
                rgba[o] = Float16(sin(fx * 7.0 + fy * 3.0) * 0.65 + 0.5)
                rgba[o + 1] = Float16(cos(fx * 5.0 - fy * 4.0) * 0.6 + 0.5)
                rgba[o + 2] = Float16(fx * 1.2 - 0.1)
                rgba[o + 3] = Float16(fy)
            }
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 16)
    }

    private func providerData(_ cg: CGImage) throws -> [UInt8] {
        let data = try XCTUnwrap(cg.dataProvider?.data) as Data
        return [UInt8](data)
    }

    private func decodeWords(_ bytes: [UInt8]) -> [UInt16] {
        precondition(bytes.count % 2 == 0)
        var words = [UInt16](repeating: 0, count: bytes.count / 2)
        for i in 0..<words.count {
            words[i] = UInt16(bytes[2 * i]) | (UInt16(bytes[2 * i + 1]) << 8)
        }
        return words
    }

    /// Independent serial reference for the 16-bit-word quantization path.
    private func serialU16Reference(_ image: DisplayImage) -> [UInt16] {
        let count = image.width * image.height * 4
        var expected = [UInt16](repeating: 0, count: count)
        for i in 0..<count {
            expected[i] = UInt16(min(max(Float(image.rgba[i]), 0), 1) * 65535 + 0.5)
        }
        return expected
    }

    private func assertWordsEqual(_ produced: [UInt16], _ expected: [UInt16],
                                  _ label: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(produced.count, expected.count, "\(label): word count", file: file, line: line)
        guard produced.count == expected.count else { return }
        for i in 0..<produced.count where produced[i] != expected[i] {
            XCTFail("\(label): word mismatch at \(i) (got \(produced[i]), expected \(expected[i]))",
                    file: file, line: line)
            return
        }
    }

    func testU16ParallelMatchesSerialReference() throws {
        let image = fixture()
        let count = width * height * 4

        let cg = try Exporter.cgImage(image, bitDepth: 16, dither: false)
        let producedBytes = try providerData(cg)
        XCTAssertEqual(producedBytes.count, count * 2)
        let produced = decodeWords(producedBytes)

        let expected = serialU16Reference(image)
        assertWordsEqual(produced, expected, "16-bit output vs serial reference")

        let againBytes = try providerData(Exporter.cgImage(image, bitDepth: 16, dither: false))
        XCTAssertEqual(producedBytes, againBytes, "two 16-bit exports determinism")
    }

    func testTenBitUsesSameU16Quantization() throws {
        let image = fixture()
        let count = width * height * 4

        let cg = try Exporter.cgImage(image, bitDepth: 10, dither: false)
        let producedBytes = try providerData(cg)
        XCTAssertEqual(producedBytes.count, count * 2)
        let produced = decodeWords(producedBytes)

        let expected = serialU16Reference(image)
        assertWordsEqual(produced, expected, "10-bit-in-16 output vs serial reference")
    }
}
