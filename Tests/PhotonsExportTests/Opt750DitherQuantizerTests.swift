import XCTest
import Foundation
import CoreGraphics
import PhotonsCore
@testable import PhotonsExport

/// 750 — the 8-bit TPDF dither path is rewritten as nested y → x → channel with hoisted hash
/// terms; output must stay byte-identical to the pre-750 serial reference (integer div/mod +
/// `ditherUniform` per sample), and non-dither 8-bit / 10-bit / 16-bit paths must be untouched.
final class Opt750DitherQuantizerTests: XCTestCase {

    // MARK: - Legacy reference (pre-750 loop, copied verbatim)

    /// Pre-750 dithered 8-bit reference: per-sample integer div/mod and two full `ditherUniform`
    /// calls, exactly as `Exporter.cgImage` was written before task 750.
    private func legacyDither8Bit(_ image: DisplayImage) -> [UInt8] {
        let w = image.width, h = image.height
        let count = w * h * 4
        var bytes = [UInt8](repeating: 0, count: count)
        let rgba = image.rgba
        rgba.withUnsafeBufferPointer { rgbaBuf in
            for y in 0..<h {
                let start = y * w * 4
                let end = start + w * 4
                for i in start..<end {
                    let pixel = i >> 2
                    let x = pixel % w
                    let py = pixel / w
                    let channel = i & 3
                    let u1 = Exporter.ditherUniform(x: x, y: py, channel: channel, salt: 0xA511_E9B3)
                    let u2 = Exporter.ditherUniform(x: x, y: py, channel: channel, salt: 0x63D8_3595)
                    let n = (u1 + u2) / 2
                    let v = Double(min(max(Float(rgbaBuf[i]), 0), 1)) * 255 + n
                    bytes[i] = UInt8(min(max(v, 0), 255).rounded())
                }
            }
        }
        return bytes
    }

    // MARK: - Fixtures / helpers

    private func syntheticImage(width: Int, height: Int, seed: UInt32) -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        var state = seed
        for i in 0..<rgba.count {
            state = state &* 1664525 &+ 1013904223
            switch i % 11 {
            case 0:
                rgba[i] = 0
            case 1:
                rgba[i] = 1
            case 2:
                rgba[i] = Float16(-0.05)
            case 3:
                rgba[i] = Float16(1.05)
            default:
                let unit = Float(state >> 8) / Float(1 << 24)
                rgba[i] = Float16(unit * 1.1 - 0.05)
            }
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 16)
    }

    private func providerData(_ cg: CGImage) throws -> [UInt8] {
        let data = try XCTUnwrap(cg.dataProvider?.data) as Data
        return [UInt8](data)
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

    private func output8Bit(_ image: DisplayImage, dither: Bool) throws -> [UInt8] {
        let cg = try Exporter.cgImage(image, bitDepth: 8, dither: dither)
        return try providerData(cg)
    }

    // MARK: - Equivalence

    func testDithered8BitMatchesLegacyReferenceByteForByte() throws {
        let sizes = [(17, 5), (33, 9), (64, 3)]
        for (index, size) in sizes.enumerated() {
            let image = syntheticImage(width: size.0, height: size.1,
                                       seed: UInt32(0x7500_0000 &+ index * 7919))
            let produced = try output8Bit(image, dither: true)
            let expected = legacyDither8Bit(image)
            assertBytesEqual(produced, expected, "750 dither \(size.0)x\(size.1)")
            XCTAssertEqual(produced.count, size.0 * size.1 * 4)
        }
    }

    func testNonDither8BitAnd10And16BitPathsUnchanged() throws {
        let sizes = [(17, 5), (33, 9), (64, 3)]
        for (index, size) in sizes.enumerated() {
            let w = size.0, h = size.1
            let image = syntheticImage(width: w, height: h,
                                       seed: UInt32(0x7501_0000 &+ index * 7907))
            let count = w * h * 4

            // 8-bit, dither off.
            let plain = try output8Bit(image, dither: false)
            var expectedPlain = [UInt8](repeating: 0, count: count)
            for i in 0..<count {
                expectedPlain[i] = UInt8(min(max(Float(image.rgba[i]), 0), 1) * 255 + 0.5)
            }
            assertBytesEqual(plain, expectedPlain, "750 plain 8-bit \(w)x\(h)")

            // 10-bit and 16-bit both store 16-bit little-endian words with maxValue 65535.
            for pair in [(10, "10-bit"), (16, "16-bit")] {
                let withDither = try Exporter.cgImage(image, bitDepth: pair.0, dither: true)
                let withoutDither = try Exporter.cgImage(image, bitDepth: pair.0, dither: false)
                let onBytes = try providerData(withDither)
                let offBytes = try providerData(withoutDither)
                assertBytesEqual(onBytes, offBytes, "750 \(pair.1) dither ignored \(w)x\(h)")
                XCTAssertEqual(onBytes.count, count * 2)
                for i in 0..<count {
                    let expected = UInt16(min(max(Float(image.rgba[i]), 0), 1) * 65535 + 0.5)
                    let le = UInt16(onBytes[i * 2]) | (UInt16(onBytes[i * 2 + 1]) << 8)
                    if le != expected {
                        XCTFail("750 \(pair.1) word \(i) at \(w)x\(h): got \(le), expected \(expected)")
                        break
                    }
                }
            }
        }
    }

    // MARK: - ditherUniform fixed vectors

    func testDitherUniformFixedVectors() {
        struct Vector {
            let x: Int, y: Int, c: Int, salt: UInt32, bits: UInt64
        }
        let vectors: [Vector] = [
            Vector(x: 0, y: 0, c: 0, salt: 0xA511_E9B3, bits: 0x3F9A_893E_821A_8940),
            Vector(x: 1, y: 0, c: 0, salt: 0xA511_E9B3, bits: 0x3FDB_920C_A6FB_920C),
            Vector(x: 0, y: 1, c: 0, salt: 0xA511_E9B3, bits: 0x3FBD_AFF2_3D9D_AFF0),
            Vector(x: 0, y: 0, c: 1, salt: 0xA511_E9B3, bits: 0x3FD0_D243_2A70_D244),
            Vector(x: 17, y: 5, c: 3, salt: 0xA511_E9B3, bits: 0x3F94_0CC8_A214_0CC0),
            Vector(x: 123, y: 456, c: 2, salt: 0xA511_E9B3, bits: 0x3FCA_B2B2_D25A_B2B4),
            Vector(x: 65535, y: 4095, c: 3, salt: 0xA511_E9B3, bits: 0xBFDA_8507_AFBA_8508),
            Vector(x: 0, y: 0, c: 0, salt: 0x63D8_3595, bits: 0xBF89_DA9A_8419_DAA0),
            Vector(x: 1, y: 0, c: 0, salt: 0x63D8_3595, bits: 0xBFB8_E9B9_E098_E9B8),
            Vector(x: 0, y: 1, c: 0, salt: 0x63D8_3595, bits: 0xBF9F_C449_461F_C450),
            Vector(x: 0, y: 0, c: 1, salt: 0x63D8_3595, bits: 0x3FB2_54AA_0292_54A8),
            Vector(x: 17, y: 5, c: 3, salt: 0x63D8_3595, bits: 0xBFD6_CF9E_DEF6_CF9F),
            Vector(x: 123, y: 456, c: 2, salt: 0x63D8_3595, bits: 0xBF85_96F5_CC15_9700),
            Vector(x: 65535, y: 4095, c: 3, salt: 0x63D8_3595, bits: 0x3FA6_B1A9_3516_B1B0),
        ]
        for v in vectors {
            let value = Exporter.ditherUniform(x: v.x, y: v.y, channel: v.c, salt: v.salt)
            XCTAssertEqual(value.bitPattern, v.bits,
                           "ditherUniform(\(v.x),\(v.y),\(v.c),\(String(v.salt, radix: 16)))")
        }
    }

    // MARK: - Performance gate

    private func nowNanos() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    func testBenchmarkNewDitherFasterThanLegacy() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else { return }
        let width = 1200, height = 800
        let image = syntheticImage(width: width, height: height, seed: 0x750B_EE01)

        // Warm up both paths once.
        _ = legacyDither8Bit(image)
        _ = try Exporter.cgImage(image, bitDepth: 8, dither: true)

        let rounds = 5
        var oldMS: [Double] = []
        var newMS: [Double] = []
        var legacyBytes = [UInt8]()
        var newBytes = [UInt8]()
        for _ in 0..<rounds {
            let t0 = nowNanos()
            legacyBytes = legacyDither8Bit(image)
            let t1 = nowNanos()
            let cg = try Exporter.cgImage(image, bitDepth: 8, dither: true)
            let t2 = nowNanos()
            newBytes = try providerData(cg)
            oldMS.append(Double(t1 - t0) / 1_000_000)
            newMS.append(Double(t2 - t1) / 1_000_000)
        }
        assertBytesEqual(newBytes, legacyBytes, "750 bench output")
        let oldMedian = oldMS.sorted()[rounds / 2]
        let newMedian = newMS.sorted()[rounds / 2]
        print(String(format: "750 bench 1200x800 · old %.2f ms · new %.2f ms · speedup %.2fx",
                     oldMedian, newMedian, oldMedian / newMedian))
        XCTAssertLessThan(newMedian, oldMedian,
                          "750 new dither loop must beat the legacy reference")
    }
}
