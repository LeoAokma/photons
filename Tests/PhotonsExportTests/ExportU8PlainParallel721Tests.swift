import XCTest
import Foundation
import CoreGraphics
import PhotonsCore
@testable import PhotonsExport

/// 721 — the 8-bit non-dither `cgImage` loop runs per-row in parallel; output must stay
/// byte-identical to the serial reference, while the 719 dithered path stays deterministic.
final class ExportU8PlainParallel721Tests: XCTestCase {

    private let width = 257
    private let height = 129

    /// 257×129 gradient/noise fixture including out-of-range and half-step samples.
    private func fixture() -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let fx = Double(x) / Double(width - 1)
                let fy = Double(y) / Double(height - 1)
                rgba[o] = Float16(sin(fx * 7.0 + fy * 3.0) * 0.85 + 0.35)
                rgba[o + 1] = Float16(cos(fx * 5.0 - fy * 4.0) * 0.6 + 0.5)
                rgba[o + 2] = Float16(fx * 1.5 - 0.25)
                rgba[o + 3] = Float16(fy * 1.2 - 0.1)
            }
        }
        // Explicit half-step values so dropping `+ 0.5` changes bytes.
        rgba[0] = Float16(0.5 / 255.0)
        rgba[1] = Float16(127.5 / 255.0)
        rgba[2] = Float16(254.5 / 255.0)
        rgba[3] = Float16(1.0)
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 16)
    }

    private func providerData(_ cg: CGImage) throws -> [UInt8] {
        let data = try XCTUnwrap(cg.dataProvider?.data) as Data
        return [UInt8](data)
    }

    /// Independent serial reference for the non-dither 8-bit path.
    private func serialPlainReference(_ image: DisplayImage) -> [UInt8] {
        let count = image.width * image.height * 4
        var expected = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            expected[i] = UInt8(min(max(Float(image.rgba[i]), 0), 1) * 255 + 0.5)
        }
        return expected
    }

    private func assertBytesEqual(_ produced: [UInt8], _ expected: [UInt8],
                                  _ label: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(produced.count, expected.count, "\(label): byte count", file: file, line: line)
        guard produced.count == expected.count else { return }
        for i in 0..<produced.count where produced[i] != expected[i] {
            XCTFail("\(label): byte mismatch at \(i) (got \(produced[i]), expected \(expected[i]))",
                    file: file, line: line)
            return
        }
    }

    func testPlainU8ParallelMatchesSerialReference() throws {
        let image = fixture()
        let count = width * height * 4

        let cg = try Exporter.cgImage(image, bitDepth: 8, dither: false)
        let produced = try providerData(cg)
        XCTAssertEqual(produced.count, count)

        let expected = serialPlainReference(image)
        assertBytesEqual(produced, expected, "plain 8-bit output vs serial reference")

        let again = try providerData(Exporter.cgImage(image, bitDepth: 8, dither: false))
        assertBytesEqual(produced, again, "two plain 8-bit exports determinism")
    }

    func testDitherAndNonDitherBothDeterministic() throws {
        let image = fixture()
        let ditherA = try providerData(Exporter.cgImage(image, bitDepth: 8, dither: true))
        let ditherB = try providerData(Exporter.cgImage(image, bitDepth: 8, dither: true))
        assertBytesEqual(ditherA, ditherB, "two dithered 8-bit exports determinism")

        let plainA = try providerData(Exporter.cgImage(image, bitDepth: 8, dither: false))
        let plainB = try providerData(Exporter.cgImage(image, bitDepth: 8, dither: false))
        assertBytesEqual(plainA, plainB, "two plain 8-bit exports determinism")
    }
}
