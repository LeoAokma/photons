import XCTest
import Foundation
import CoreGraphics
import PhotonsCore
@testable import PhotonsExport

/// 747 — HLG encoding lookup table + per-row parallel must be bit-identical to the original
/// serial `HLGCurve.signal` loop, and measurably faster on a frame-sized input.
final class Opt747HLGTableTests: XCTestCase {

    // MARK: - exhaustive table check

    func testLookupTableMatchesSignalExhaustively() {
        let table = HDREncoding.hlgSignalTable
        XCTAssertEqual(table.count, 65536)
        var mismatches = 0
        for bits in 0..<65536 {
            let value = Double(Float(Float16(bitPattern: UInt16(bits))))
            let expected = HDREncoding.HLGCurve.signal(forLinear: value)
            let actual = table[bits]
            if expected.isNaN || actual.isNaN {
                if !(expected.isNaN && actual.isNaN) { mismatches += 1 }
            } else if expected.bitPattern != actual.bitPattern {
                mismatches += 1
            }
        }
        XCTAssertEqual(mismatches, 0, "table must match HLGCurve.signal for all 65536 half-float bit patterns")
    }

    // MARK: - reference (old serial) implementation

    private func oldSerialWords(_ linear: LinearPixels) -> [UInt16] {
        let w = linear.width, h = linear.height
        var words = [UInt16](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: words.count, by: 4) {
            let alpha = Double(min(max(Float(linear.rgba[i + 3]), 0), 1))
            for c in 0..<3 {
                let signal = HDREncoding.HLGCurve.signal(
                    forLinear: Double(Float(linear.rgba[i + c])))
                let code = min(max((signal * alpha * 65535.0).rounded(), 0), 65535)
                words[i + c] = UInt16(code)
            }
            words[i + 3] = UInt16((alpha * 65535.0).rounded())
        }
        return words
    }

    private func words(from data: Data) -> [UInt16] {
        data.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: UInt16.self))
        }
    }

    private func makeLinear(width w: Int, height h: Int) -> LinearPixels {
        // Sample values cover zero, negatives, subnormals, mid-tones, 1.0, >1 (HLG ceiling),
        // NaN/Inf and alpha values outside [0, 1].
        let samples: [Float16] = [
            0, -0.0, -0.5, -1.25, 1e-4, 0.001, 0.01, 0.05, 0.1, 0.18, 0.25, 0.5, 0.75,
            1.0, 1.2, 2.0, 4.926, 8.0, 100.0, Float16.infinity, Float16.nan,
        ]
        let alphas: [Float16] = [0, 0.25, 0.5, 0.75, 1.0, 1.5, -0.25, 1e-3]
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let p = y * w + x
                for c in 0..<3 {
                    let idx = (p * 3 + c * 7 + y * 3 + x) % samples.count
                    rgba[p * 4 + c] = samples[idx]
                }
                rgba[p * 4 + 3] = alphas[(p + y) % alphas.count]
            }
        }
        return LinearPixels(width: w, height: h, rgba: rgba, primaries: .displayP3)
    }

    func testEncodedWordsMatchSerialReference() throws {
        // Widths that are not multiples of 8 and heights tall enough to exercise the last row.
        for (w, h) in [(17, 5), (36, 8), (1, 3), (7, 1)] {
            let linear = makeLinear(width: w, height: h)
            let expected = oldSerialWords(linear)
            let produced = words(from: HDREncoding.hlgEncodedData(linear))
            XCTAssertEqual(produced.count, expected.count, "word count for \(w)x\(h)")
            XCTAssertEqual(produced, expected, "word mismatch for \(w)x\(h)")
            XCTAssertTrue(produced.count == w * h * 4)
        }
    }

    func testCGImageProviderBytesMatchReference() throws {
        let w = 17, h = 5
        let linear = makeLinear(width: w, height: h)
        let expected = oldSerialWords(linear)
        let display = DisplayImage(width: w, height: h,
                                   rgba: [Float16](repeating: 1, count: w * h * 4),
                                   primaries: .displayP3, bitDepth: 16)
        let image = display.withLinear(linear)
        let cg = try HDREncoding.cgImage(for: image, kind: .hlg)
        let data = try XCTUnwrap(cg.dataProvider?.data) as Data
        XCTAssertEqual(words(from: data), expected)
    }

    // MARK: - performance gate (PHOTONS_BENCH=1)

    private func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        return s[s.count / 2]
    }

    func testBenchmarkTableParallelBeatsOldSerial() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("PHOTONS_BENCH=1 not set")
        }
        // Warm the lazy table before timing; one-time build is not part of per-frame cost.
        _ = HDREncoding.hlgSignalTable

        let w = 1200, h = 800
        let linear = makeLinear(width: w, height: h)

        // Warm both paths once.
        _ = oldSerialWords(linear)
        _ = HDREncoding.hlgEncodedData(linear)

        let rounds = 5
        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        var oldChecksums: [UInt64] = []
        var newChecksums: [UInt64] = []
        var firstOld: [UInt16]?
        var firstNew: [UInt16]?

        for round in 0..<rounds {
            // Alternate order to cancel cache/thermal drift.
            if round % 2 == 0 {
                let t0 = DispatchTime.now().uptimeNanoseconds
                let old = oldSerialWords(linear)
                oldTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                let t1 = DispatchTime.now().uptimeNanoseconds
                let new = words(from: HDREncoding.hlgEncodedData(linear))
                newTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6)
                if firstOld == nil { firstOld = old; firstNew = new }
                oldChecksums.append(old.reduce(0) { $0 &+ UInt64($1) })
                newChecksums.append(new.reduce(0) { $0 &+ UInt64($1) })
            } else {
                let t1 = DispatchTime.now().uptimeNanoseconds
                let new = words(from: HDREncoding.hlgEncodedData(linear))
                newTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6)
                let t0 = DispatchTime.now().uptimeNanoseconds
                let old = oldSerialWords(linear)
                oldTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                if firstOld == nil { firstOld = old; firstNew = new }
                oldChecksums.append(old.reduce(0) { $0 &+ UInt64($1) })
                newChecksums.append(new.reduce(0) { $0 &+ UInt64($1) })
            }
        }

        XCTAssertEqual(firstNew, firstOld, "benchmark input must encode identically")
        XCTAssertEqual(newChecksums, oldChecksums, "all rounds must encode identically")

        let oldMedian = median(oldTimes)
        let newMedian = median(newTimes)
        let speedup = oldMedian / max(newMedian, 1e-9)
        print(String(format: "Opt747HLG bench %dx%d old=%.2f ms new=%.2f ms speedup=%.2fx (old=%@ new=%@)",
                     w, h, oldMedian, newMedian, speedup,
                     oldTimes.map { String(format: "%.1f", $0) }.joined(separator: ","),
                     newTimes.map { String(format: "%.1f", $0) }.joined(separator: ",")))
        XCTAssertLessThan(newMedian, oldMedian,
                          "new table+parallel HLG encode must be faster than old serial encode")
    }
}
