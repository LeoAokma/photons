import XCTest
import CoreGraphics
@testable import PhotonsExport
import PhotonsCore

/// 631 — `Exporter.cgImage` writes straight into the single `Data` backing `CGDataProvider`;
/// outputs must stay byte-identical to the reference formulas for 8-bit (dither on/off) and
/// 10/16-bit words.
final class ExportBuffer631Tests: XCTestCase {

    private let width = 16
    private let height = 8

    /// 16×8 RGBA fixture with 0, 0.5, 1, slightly negative and slightly above 1, plus boundary
    /// values that exercise rounding on every channel.
    private func fixture() -> DisplayImage {
        let samples: [Float16] = [
            0, 0.5, 1, -0.05, 1.05,
            0.001, 0.004, 0.249, 0.251, 0.5,
            0.749, 0.751, 0.96, 0.98, 0.99, 1.001,
        ]
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height * 4) {
            rgba[i] = samples[(i * 7 + i / 4) % samples.count]
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 16)
    }

    private func providerData(_ cg: CGImage) throws -> Data {
        try XCTUnwrap(cg.dataProvider?.data) as Data
    }

    func test8BitBytesMatchTheFormula() throws {
        let image = fixture()
        let cg = try Exporter.cgImage(image, bitDepth: 8, dither: false)
        XCTAssertEqual(cg.width, width)
        XCTAssertEqual(cg.height, height)
        XCTAssertEqual(cg.bitsPerComponent, 8)
        XCTAssertEqual(cg.bytesPerRow, width * 4)

        let produced = try providerData(cg)
        let count = width * height * 4
        XCTAssertEqual(produced.count, count)
        var expected = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            expected[i] = UInt8(min(max(Float(image.rgba[i]), 0), 1) * 255 + 0.5)
        }
        XCTAssertEqual(produced, Data(expected))
    }

    func test16BitBytesMatchTheFormula() throws {
        let image = fixture()
        let cg = try Exporter.cgImage(image, bitDepth: 16, dither: false)
        XCTAssertEqual(cg.width, width)
        XCTAssertEqual(cg.height, height)
        XCTAssertEqual(cg.bitsPerComponent, 16)
        XCTAssertEqual(cg.bytesPerRow, width * 8)

        let produced = try providerData(cg)
        let count = width * height * 4
        XCTAssertEqual(produced.count, count * 2)
        let bytes = [UInt8](produced)
        for i in 0..<count {
            let expected = UInt16(min(max(Float(image.rgba[i]), 0), 1) * 65535 + 0.5)
            let le = UInt16(bytes[i * 2]) | (UInt16(bytes[i * 2 + 1]) << 8)
            XCTAssertEqual(le, expected, "word \(i)")
        }
    }

    func testDitherStillMatchesTheReference() throws {
        let image = fixture()
        let cg = try Exporter.cgImage(image, bitDepth: 8, dither: true)
        let produced = try providerData(cg)
        let count = width * height * 4
        XCTAssertEqual(produced.count, count)
        let bytes = [UInt8](produced)
        for i in 0..<count {
            let pixel = i >> 2
            let x = pixel % width
            let y = pixel / width
            let channel = i & 3
            let u1 = Exporter.ditherUniform(x: x, y: y, channel: channel, salt: 0xA511_E9B3)
            let u2 = Exporter.ditherUniform(x: x, y: y, channel: channel, salt: 0x63D8_3595)
            let n = (u1 + u2) / 2
            let v = Double(min(max(Float(image.rgba[i]), 0), 1)) * 255 + n
            let expected = UInt8(min(max(v, 0), 255).rounded())
            XCTAssertEqual(bytes[i], expected, "byte \(i)")
        }
    }

    func testDitherAndNoDitherOutputsDiffer() throws {
        let image = fixture()
        let on = try providerData(Exporter.cgImage(image, bitDepth: 8, dither: true))
        let off = try providerData(Exporter.cgImage(image, bitDepth: 8, dither: false))
        XCTAssertNotEqual(on, off)
    }
}
