import XCTest
import Foundation
import CoreGraphics
import PhotonsCore
@testable import PhotonsExport

/// 719 — the 8-bit dithered export loop runs per-row in parallel; output must stay
/// byte-identical to the serial TPDF reference, and the non-dither branch must be unchanged.
final class ExportDitherParallel719Tests: XCTestCase {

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

    /// Independent serial reference for the dithered 8-bit path.
    private func serialDitherReference(_ image: DisplayImage) -> [UInt8] {
        let w = image.width, h = image.height
        let count = w * h * 4
        var expected = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            let pixel = i >> 2
            let x = pixel % w
            let y = pixel / w
            let channel = i & 3
            let u1 = Exporter.ditherUniform(x: x, y: y, channel: channel, salt: 0xA511_E9B3)
            let u2 = Exporter.ditherUniform(x: x, y: y, channel: channel, salt: 0x63D8_3595)
            let n = (u1 + u2) / 2
            let v = Double(min(max(Float(image.rgba[i]), 0), 1)) * 255 + n
            expected[i] = UInt8(min(max(v, 0), 255).rounded())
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

    func testDitherParallelMatchesSerialReference() throws {
        let image = fixture()
        let count = width * height * 4

        let cg = try Exporter.cgImage(image, bitDepth: 8, dither: true)
        let produced = try providerData(cg)
        XCTAssertEqual(produced.count, count)

        let expected = serialDitherReference(image)
        assertBytesEqual(produced, expected, "dithered output vs serial reference")

        let again = try providerData(Exporter.cgImage(image, bitDepth: 8, dither: true))
        assertBytesEqual(produced, again, "two dithered exports determinism")
    }

    func testNonDitherBranchUnchanged() throws {
        let image = fixture()
        let count = width * height * 4
        let produced = try providerData(Exporter.cgImage(image, bitDepth: 8, dither: false))
        XCTAssertEqual(produced.count, count)

        var expected = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            expected[i] = UInt8(min(max(Float(image.rgba[i]), 0), 1) * 255 + 0.5)
        }
        assertBytesEqual(produced, expected, "non-dither output vs serial reference")
    }
}
