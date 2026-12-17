import XCTest
import CoreGraphics
import PhotonsCore
@testable import PhotonsExport

/// 640 — HLG writes straight into the single `Data` backing its provider, and PQ hands its linear
/// buffer to `CIImage` without copying. HLG bytes must still match the reference formula, and the
/// no-copy PQ image must stay valid after the source arrays would have been deallocated.
final class HDRBuffer640Tests: XCTestCase {

    private let width = 8
    private let height = 4

    private let values: [Float16] = [0, 0.5, 1.0, 1.2]

    /// 8×4 linear fixture: 0 / 0.5 / 1.0 / 1.2 (HDR above white), alpha alternating 1.0 / 0.5.
    private func fixture() -> DisplayImage {
        var linear = [Float16](repeating: 0, count: width * height * 4)
        var display = [Float16](repeating: 0, count: width * height * 4)
        for p in 0..<(width * height) {
            let o = p * 4
            for c in 0..<3 {
                let v = values[(p + c) % values.count]
                linear[o + c] = v
                display[o + c] = min(v, 1)
            }
            let alpha: Float16 = p % 2 == 0 ? 1.0 : 0.5
            linear[o + 3] = alpha
            display[o + 3] = alpha
        }
        let base = DisplayImage(width: width, height: height, rgba: display,
                                primaries: .displayP3, bitDepth: 16)
        return base.withLinear(LinearPixels(width: width, height: height, rgba: linear,
                                            primaries: .displayP3))
    }

    private func renderRGBA8(_ cg: CGImage) throws -> Data {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var buf = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        try buf.withUnsafeMutableBytes { raw in
            let info = CGImageAlphaInfo.premultipliedLast.rawValue
            let ctx = try XCTUnwrap(CGContext(data: raw.baseAddress, width: cg.width,
                                              height: cg.height, bitsPerComponent: 8,
                                              bytesPerRow: cg.width * 4, space: space,
                                              bitmapInfo: info))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        return Data(buf)
    }

    // MARK: - HLG bytes match the reference formula

    func testHLGBytesMatchFormula() throws {
        let image = fixture()
        let linear = try XCTUnwrap(image.linear)
        let cg = try HDREncoding.cgImage(for: image, kind: .hlg)

        XCTAssertEqual(cg.width, width)
        XCTAssertEqual(cg.height, height)
        XCTAssertEqual(cg.bitsPerComponent, 16)
        XCTAssertEqual(cg.bitsPerPixel, 64)
        XCTAssertEqual(cg.bytesPerRow, width * 8)

        let produced = try XCTUnwrap(cg.dataProvider?.data) as Data
        let bytes = [UInt8](produced)
        let count = width * height * 4
        XCTAssertEqual(bytes.count, count * 2)

        for i in 0..<count {
            let pixel = i >> 2
            let channel = i & 3
            let alpha = Double(min(max(Float(linear.rgba[pixel * 4 + 3]), 0), 1))
            let expected: UInt16
            if channel < 3 {
                let signal = HDREncoding.HLGCurve.signal(
                    forLinear: Double(Float(linear.rgba[i])))
                expected = UInt16(min(max((signal * alpha * 65535.0).rounded(), 0), 65535))
            } else {
                expected = UInt16((alpha * 65535.0).rounded())
            }
            let le = UInt16(bytes[i * 2]) | (UInt16(bytes[i * 2 + 1]) << 8)
            XCTAssertEqual(le, expected, "word \(i) (pixel \(pixel), channel \(channel))")
        }
    }

    // MARK: - PQ no-copy buffer outlives its local source

    private func makePQ() throws -> CGImage {
        let w = width, h = height
        var display = [Float16](repeating: 1, count: w * h * 4)
        var linear = [Float16](repeating: 1, count: w * h * 4)
        for p in 0..<(w * h) {
            let o = p * 4
            for c in 0..<3 {
                let v = values[(p + c) % values.count]
                linear[o + c] = v
                display[o + c] = min(v, 1)
            }
            let alpha: Float16 = p % 2 == 0 ? 1.0 : 0.5
            linear[o + 3] = alpha
            display[o + 3] = alpha
        }
        let base = DisplayImage(width: w, height: h, rgba: display,
                                primaries: .displayP3, bitDepth: 16)
        let image = base.withLinear(LinearPixels(width: w, height: h, rgba: linear,
                                                 primaries: .displayP3))
        return try HDREncoding.cgImage(for: image, kind: .pq)
    }

    func testPQEncodeSurvivesInputDeallocation() throws {
        let first = try makePQ()
        let second = try makePQ()

        XCTAssertEqual(first.width, width)
        XCTAssertEqual(first.height, height)

        let firstBytes = try renderRGBA8(first)
        let secondBytes = try renderRGBA8(second)
        XCTAssertEqual(firstBytes, secondBytes, "PQ bitmap must be deterministic after locals die")
        XCTAssertFalse(firstBytes.allSatisfy { $0 == 0 }, "PQ render must contain non-zero pixels")

        // The bright (linear 1.2) pixel region must not collapse to black.
        let center = ((height / 2) * width + width / 2) * 4
        let slice = [UInt8](firstBytes)[center..<(center + 3)]
        XCTAssertTrue(slice.contains { $0 > 0 }, "center pixel must carry reasonable colour")
    }

    // MARK: - PQ and HLG are stable across calls

    func testPQAndHLGOutputsAreStableAcrossCalls() throws {
        let image = fixture()

        let pq1 = try renderRGBA8(try HDREncoding.cgImage(for: image, kind: .pq))
        let pq2 = try renderRGBA8(try HDREncoding.cgImage(for: image, kind: .pq))
        XCTAssertEqual(pq1, pq2)

        let hlg1 = try HDREncoding.cgImage(for: image, kind: .hlg)
        let hlg2 = try HDREncoding.cgImage(for: image, kind: .hlg)
        let hlgBytes1 = try XCTUnwrap(hlg1.dataProvider?.data) as Data
        let hlgBytes2 = try XCTUnwrap(hlg2.dataProvider?.data) as Data
        XCTAssertEqual(hlgBytes1, hlgBytes2)
    }
}
