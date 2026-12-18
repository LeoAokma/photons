import XCTest
@testable import PhotonsCore

/// 762 — the RGB channels of a histogram measurement are a lookup by `Float16` bit pattern.
///
/// The table is built through `combinedIndex` itself, so the claim this file pins is exactness, not
/// approximation:
///
///   ① every one of the 65 536 half-float bit patterns maps to the same combined bin index the
///      arithmetic path returns, for the default parameters and for a non-default bin count (and the
///      encoded key);
///   ② counting a synthetic image with negatives, zeros, >1, ±∞, NaN and extreme values through the
///      table produces the exact same `Histogram` as the arithmetic path — every bin, tail bin,
///      ratio, `belowZero` and `sampleCount` — on the linear `compute`, `computeEncoded` and
///      `computeFrameSample` (luma in alpha) paths.
final class Opt762HistogramLUTTests: XCTestCase {

    // MARK: - ① exhaustive table equivalence

    func testLUTMatchesCombinedIndexForAll65536BitPatterns() {
        let cases: [(sdrBins: Int, scale: Float, encoded: Bool)] = [
            (256, 256, false),
            (64, 64, false),
            (256, 256, true),
        ]
        for c in cases {
            let table = Histogram.cachedLUT(sdrBins: c.sdrBins, scale: c.scale, encoded: c.encoded)
            XCTAssertEqual(table.count, 65_536)
            var firstMismatch: String?
            for bits in 0..<65_536 {
                let v = Float(Float16(bitPattern: UInt16(bits)))
                let expected = Histogram.combinedIndex(v, sdrBins: c.sdrBins,
                                                       scale: c.scale, encoded: c.encoded)
                let actual = Int(table[bits])
                if actual != expected {
                    firstMismatch = "bins=\(c.sdrBins) encoded=\(c.encoded) bits=0x\(String(bits, radix: 16)) v=\(v): table=\(actual) expected=\(expected)"
                    break
                }
            }
            XCTAssertNil(firstMismatch, "table must match combinedIndex for all 65536 patterns")
        }
    }

    // MARK: - ② counting equivalence

    /// A synthetic image with every edge the counters know about: negative, −0, exact zero, the OETF
    /// knee, mid grey, white, above white (tail), several stops, NaN, ±∞ and half-float extremes.
    /// Some values have deliberately odd bit patterns so a one-bit table fault cannot hide.
    private func syntheticImage(width: Int = 32, height: Int = 16) -> DisplayImage {
        let values: [Float16] = [
            0, -0.0, 0.001, 0.0031308, 0.0031309, 0.02, 0.18, 0.5, 0.999, 1.0, 1.001, 1.5,
            2.0, 4.926, 8.0, 100.0, -0.001, -0.02, -1.0, 65504,
            .infinity, -.infinity, .nan,
            Float16(bitPattern: 0x3C01), Float16(bitPattern: 0xBC01),
            Float16.leastNonzeroMagnitude, Float16.greatestFiniteMagnitude,
        ]
        let alphas: [Float16] = [
            0, 0.25, 0.5, 0.75, 1.0, 1.001, 1.5, 8.0, -0.25, 0, .nan, .infinity,
            Float16(bitPattern: 0x3C01),
        ]
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = y * width + x
                let o = p * 4
                rgba[o] = values[(p &* 7 &+ y &* 3) % values.count]
                rgba[o + 1] = values[(p &* 11 &+ x &* 5 &+ 3) % values.count]
                rgba[o + 2] = values[(p &* 13 &+ x &* 7 &+ 9) % values.count]
                rgba[o + 3] = alphas[(p &* 3 &+ y) % alphas.count]
            }
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .rec2020, bitDepth: 16)
    }

    private func assertIdentical(_ lhs: Histogram, _ rhs: Histogram, _ label: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(lhs.sampleCount, rhs.sampleCount, "\(label): sampleCount", file: file, line: line)
        XCTAssertEqual(lhs.binCount, rhs.binCount, "\(label): binCount", file: file, line: line)
        XCTAssertEqual(lhs, rhs, "\(label): whole histogram", file: file, line: line)
        for channel in Histogram.Channel.allCases {
            XCTAssertEqual(lhs[channel].bins, rhs[channel].bins,
                           "\(label): \(channel.rawValue) bins", file: file, line: line)
            XCTAssertEqual(lhs[channel].hdrBins, rhs[channel].hdrBins,
                           "\(label): \(channel.rawValue) hdrBins", file: file, line: line)
            XCTAssertEqual(lhs[channel].clippedHDR, rhs[channel].clippedHDR,
                           "\(label): \(channel.rawValue) clippedHDR", file: file, line: line)
            XCTAssertEqual(lhs[channel].clippedScreen, rhs[channel].clippedScreen,
                           "\(label): \(channel.rawValue) clippedScreen", file: file, line: line)
            XCTAssertEqual(lhs[channel].clippedBlack, rhs[channel].clippedBlack,
                           "\(label): \(channel.rawValue) clippedBlack", file: file, line: line)
            XCTAssertEqual(lhs[channel].belowZero, rhs[channel].belowZero,
                           "\(label): \(channel.rawValue) belowZero", file: file, line: line)
        }
    }

    func testCountingEquivalenceAcrossAllPaths() {
        let image = syntheticImage()
        let sample = LinearSample(width: image.width, height: image.height, rgba: image.rgba)

        for bins in [256, 64] {
            // Linear `compute(LinearSample)` path (encoded = false, luma derived from RGB).
            let linearOld = Histogram.compute(sample, bins: bins, lutPolicy: .disabled)
            let linearNew = Histogram.compute(sample, bins: bins, lutPolicy: .enabled)
            assertIdentical(linearNew, linearOld, "linear bins=\(bins)")
            XCTAssertGreaterThan(linearOld.red.belowZero, 0, "fixture must exercise negatives")
            XCTAssertGreaterThan(linearOld.red.hdrBins.reduce(0, +), 0, "fixture must exercise tail")

            // DisplayImage `compute` / `computeEncoded` path (encoded = true, luma in RGB).
            let encodedOld = Histogram.compute(image, bins: bins, headroom: 1,
                                               lumaInAlpha: false, lutPolicy: .disabled)
            let encodedNew = Histogram.compute(image, bins: bins, headroom: 1,
                                               lumaInAlpha: false, lutPolicy: .enabled)
            assertIdentical(encodedNew, encodedOld, "encoded bins=\(bins)")

            // `computeFrameSample` path (encoded = true, luma in alpha).
            let frameOld = Histogram.compute(image, bins: bins, headroom: 1,
                                             lumaInAlpha: true, lutPolicy: .disabled)
            let frameNew = Histogram.compute(image, bins: bins, headroom: 1,
                                             lumaInAlpha: true, lutPolicy: .enabled)
            assertIdentical(frameNew, frameOld, "frame sample bins=\(bins)")
            XCTAssertGreaterThan(frameOld.luma.hdrBins.reduce(0, +), 0,
                                 "fixture must exercise the frame's luma tail")
        }

        // Public entry points (with the keys now cached) must also match the arithmetic reference.
        let publicLinear = Histogram.compute(sample, bins: 256)
        assertIdentical(publicLinear, Histogram.compute(sample, bins: 256, lutPolicy: .disabled),
                        "public linear")
        let publicEncoded = Histogram.compute(image, bins: 256)
        assertIdentical(publicEncoded,
                        Histogram.compute(image, bins: 256, headroom: 1,
                                          lumaInAlpha: false, lutPolicy: .disabled),
                        "public encoded")
        let publicFrame = Histogram.computeFrameSample(image, bins: 256)
        assertIdentical(publicFrame,
                        Histogram.compute(image, bins: 256, headroom: 1,
                                          lumaInAlpha: true, lutPolicy: .disabled),
                        "public frame sample")
    }

    // MARK: - performance gate (PHOTONS_BENCH=1)

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private func benchmarkSample(width: Int, height: Int) -> LinearSample {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        var state: UInt32 = 0x762_2026
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                // Deterministic pseudo-random values across black…several stops above white,
                // with occasional negatives and NaNs, so every path of combinedIndex is hit.
                state = state &* 1_664_525 &+ 1_013_904_223
                func next() -> Float16 {
                    state = state &* 1_664_525 &+ 1_013_904_223
                    let u = Float((state >> 8) & 0xFF_FFFF) / Float(0xFF_FFFF)
                    switch state & 0x3F {
                    case 0: return Float16(-0.25 * u)
                    case 1: return Float16(1.0 + 15.0 * u)
                    case 2: return .nan
                    default: return Float16(u)
                    }
                }
                rgba[o] = next()
                rgba[o + 1] = next()
                rgba[o + 2] = next()
                rgba[o + 3] = 1
            }
        }
        return LinearSample(width: width, height: height, rgba: rgba)
    }

    func testBenchmarkTabulatedCountBeatsArithmetic() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("PHOTONS_BENCH=1 not set")
        }

        // First-build cost of one table on a key no other test uses (same 65 536-entry loop as the
        // default key).
        let buildStart = DispatchTime.now().uptimeNanoseconds
        let freshTable = Histogram.cachedLUT(sdrBins: 63, scale: 63, encoded: false)
        let buildMs = Double(DispatchTime.now().uptimeNanoseconds - buildStart) / 1e6
        XCTAssertEqual(freshTable.count, 65_536)
        print(String(format: "Opt762 LUT first build (bins=63): %.2f ms", buildMs))

        let width = 1024, height = 562 // 575 488 px, the 1024-long-edge grid class
        let sample = benchmarkSample(width: width, height: height)

        // Warm both paths (also installs the default key's table before timing).
        let oldRef = Histogram.compute(sample, bins: 256, headroom: 1, lutPolicy: .disabled)
        let newRef = Histogram.compute(sample, bins: 256, headroom: 1, lutPolicy: .enabled)
        assertIdentical(newRef, oldRef, "benchmark fixture")

        let rounds = 7
        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        for round in 0..<rounds {
            if round % 2 == 0 {
                let t0 = DispatchTime.now().uptimeNanoseconds
                let old = Histogram.compute(sample, bins: 256, headroom: 1, lutPolicy: .disabled)
                oldTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                let t1 = DispatchTime.now().uptimeNanoseconds
                let new = Histogram.compute(sample, bins: 256, headroom: 1, lutPolicy: .enabled)
                newTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6)
                XCTAssertEqual(new.sampleCount, old.sampleCount)
            } else {
                let t1 = DispatchTime.now().uptimeNanoseconds
                let new = Histogram.compute(sample, bins: 256, headroom: 1, lutPolicy: .enabled)
                newTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6)
                let t0 = DispatchTime.now().uptimeNanoseconds
                let old = Histogram.compute(sample, bins: 256, headroom: 1, lutPolicy: .disabled)
                oldTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                XCTAssertEqual(new.sampleCount, old.sampleCount)
            }
        }

        let oldMedian = median(oldTimes)
        let newMedian = median(newTimes)
        print(String(format: "Opt762 bench %dx%d old=%.2f ms new=%.2f ms speedup=%.2fx (old=%@ new=%@) build=%.2f ms",
                     width, height, oldMedian, newMedian, oldMedian / max(newMedian, 1e-9),
                     oldTimes.map { String(format: "%.1f", $0) }.joined(separator: ","),
                     newTimes.map { String(format: "%.1f", $0) }.joined(separator: ","),
                     buildMs))
        XCTAssertLessThan(newMedian, oldMedian,
                          "tabulated RGB count must be faster than the arithmetic path")
    }
}
