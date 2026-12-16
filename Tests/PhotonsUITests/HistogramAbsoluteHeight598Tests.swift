import XCTest
import AppKit
import Foundation
import PhotonsCore
import PhotonsUI

/// 598 — a histogram bin's height is an **absolute share of the sample**, not a fraction of the
/// tallest bin. 614 reshaped that mapping into line below / logarithm above, with a hard corner at
/// `p_knee`; 621 replaced that corner with a C1 smoothstep blend of the two log-slopes:
///
///     q = 2/3 − 0.01,  a = 2σ,  x = ln(p / p_knee),  x_end = ln(1 / p_knee)
///     F(T) = ∫_0^T (3u² − 2u³)·e^{a·u} du,  K = F(1)
///     C = 0.01 + q·e^σ − a·q·e^{−σ}·K,  B = (1 − C) / x_end
///
///     h(0) = 0;  h(p ≥ 1) = 1
///     x ≤ −σ:     h = 0.01 + q·e^x
///     −σ < x < σ: T = (x + σ) / a
///                 h = 0.01 + q·e^x − a·q·e^{−σ}·F(T) + B·a·(T³ − T⁴/2)
///     x ≥ σ:      h = C + B·x
///
/// `p_knee` is the single calibration constant, fixed so the filename-first-16 demo SDR area
/// median is 0.30 ± 0.02; the full library median is reported alongside it (`local/REPORT.md`).
///
/// Everything here is pure arithmetic on `HistogramPlot` / `HistogramCardFormat.points`; the area
/// test reads the demo library's stored bins, so no window and no Metal device are needed.
final class HistogramAbsoluteHeight598Tests: XCTestCase {

    private let binCount = 256
    private let plot = NSRect(x: 0, y: 0, width: 300, height: 58)

    private func channel(_ counts: [Int: Int], hdr: [Int: Int] = [:]) -> HistogramChannel {
        HistogramChannel(bins: (0..<binCount).map { counts[$0] ?? 0 },
                         hdrBins: (0..<Histogram.hdrBinCount).map { hdr[$0] ?? 0 },
                         clippedHDR: 0, clippedScreen: 0, clippedBlack: 0)
    }

    private func drawnHeight(_ points: [CGPoint], at index: Int,
                             axis: HistogramAxis) -> Double {
        Double((axis.plot.maxY - points[index + 1].y) / axis.plot.height)
    }

    private func points(_ channel: HistogramChannel, totalSamples: Int,
                        axis: HistogramAxis) -> [CGPoint] {
        HistogramCardFormat.points(channel, binCount: binCount, axis: axis,
                                   totalSamples: totalSamples)
    }

    // MARK: - test-side closed forms (independent re-statement of the 621 contract)

    private struct CurveConstants {
        let knee: Double
        let sigma: Double
        let a: Double
        let q: Double
        let minimum: Double
        let C: Double
        let B: Double
    }

    private func mixAntiderivative(_ s: Double, a: Double) -> Double {
        let a2 = a * a
        let a3 = a2 * a
        let a4 = a3 * a
        return 3 * (s * s / a - 2 * s / a2 + 2 / a3)
            - 2 * (s * s * s / a - 3 * s * s / a2 + 6 * s / a3 - 6 / a4)
    }

    private func curveConstants(knee: Double) -> CurveConstants {
        let sigma = HistogramPlot.absoluteHeightMixHalfWidth
        let a = 2 * sigma
        let minimum = HistogramPlot.absoluteHeightMin
        let q = HistogramPlot.absoluteHeightTop - minimum
        let g0 = 6 / (a * a * a) + 12 / (a * a * a * a)
        let F1 = exp(a) * mixAntiderivative(1, a: a) - g0
        let C = minimum + q * exp(sigma) - a * q * exp(-sigma) * F1
        let B = (1 - C) / log(1 / knee)
        return CurveConstants(knee: knee, sigma: sigma, a: a, q: q, minimum: minimum,
                              C: C, B: B)
    }

    private func mixFormula(x: Double, knee: Double) -> Double {
        let c = curveConstants(knee: knee)
        let a = c.a
        let t = (x + c.sigma) / a
        let g0 = 6 / (a * a * a) + 12 / (a * a * a * a)
        let F = t == 0 ? 0 : exp(a * t) * mixAntiderivative(t, a: a) - g0
        return c.minimum + c.q * exp(x)
            - a * c.q * exp(-c.sigma) * F
            + c.B * a * (t * t * t - t * t * t * t / 2)
    }

    private func simpsonFOne(a: Double, n: Int = 20_000) -> Double {
        let h = 1.0 / Double(n)
        var sum = 0.0
        for i in 0...n {
            let u = Double(i) * h
            let weight: Double = i == 0 || i == n ? 1 : (i % 2 == 1 ? 4 : 2)
            sum += weight * (3 * u * u - 2 * u * u * u) * exp(a * u)
        }
        return sum * h / 3.0
    }

    // MARK: - ① 621: anchors

    func testTheBlendedCurveAnchors() {
        XCTAssertEqual(HistogramPlot.absoluteHeight(0), 0, accuracy: 1e-12)
        XCTAssertEqual(HistogramPlot.absoluteHeight(1), 1, accuracy: 1e-12)
        XCTAssertEqual(HistogramPlot.absoluteHeight(2), 1, accuracy: 1e-12)

        let knee = HistogramPlot.absoluteHeightKnee
        let c = curveConstants(knee: knee)
        let sigma = c.sigma

        // Cross-check the closed-form integral against Simpson quadrature.
        let g0 = 6 / (c.a * c.a * c.a) + 12 / (c.a * c.a * c.a * c.a)
        let F1 = exp(c.a) * mixAntiderivative(1, a: c.a) - g0
        XCTAssertEqual(F1, simpsonFOne(a: c.a), accuracy: 1e-10,
                       "F(1) closed form must match numerical integration")

        let tiny = HistogramPlot.absoluteHeight(1e-6)
        print(String(format: "621 ANCHOR p=1e-6  h=%.9f (min %.4f)", tiny,
                     HistogramPlot.absoluteHeightMin))
        XCTAssertEqual(tiny, HistogramPlot.absoluteHeightMin, accuracy: 0.002,
                       "p → 0+ 极限应为 absoluteHeightMin")

        let leftP = knee * exp(-sigma)
        let leftExpected = c.minimum + c.q * exp(-sigma)
        let leftActual = HistogramPlot.absoluteHeight(leftP)
        print(String(format: "621 ANCHOR left edge p=%.9f  h=%.12f (expected %.12f)",
                     leftP, leftActual, leftExpected))
        XCTAssertEqual(leftActual, leftExpected, accuracy: 1e-9,
                       "h(p_knee·e^{−σ}) = 0.01 + q·e^{−σ}")
        XCTAssertEqual(leftExpected, 0.4502, accuracy: 0.001)

        let rightP = knee * exp(sigma)
        let rightExpected = c.C + c.B * sigma
        let rightActual = HistogramPlot.absoluteHeight(rightP)
        print(String(format: "621 ANCHOR right edge p=%.9f  h=%.12f (expected %.12f)",
                     rightP, rightActual, rightExpected))
        XCTAssertEqual(rightActual, rightExpected, accuracy: 1e-9,
                       "h(p_knee·e^{σ}) = C + B·σ")
        XCTAssertEqual(rightExpected, 0.7042, accuracy: 0.001)

        let probes = [1e-3, 2e-3, 4e-3, 8e-3, 1.6e-2, 3e-2, 0.1, 0.5]
        for p in probes {
            print(String(format: "621 PROBE p=%.9f  h=%.9f", p, HistogramPlot.absoluteHeight(p)))
        }
        print(String(format: "621 ANCHOR h(knee)=%.12f  h(0.001)=%.9f  h(0.004)=%.9f",
                     HistogramPlot.absoluteHeight(knee),
                     HistogramPlot.absoluteHeight(0.001),
                     HistogramPlot.absoluteHeight(0.004)))

        XCTAssertEqual(HistogramPlot.absoluteHeightTop, 2.0 / 3.0, accuracy: 1e-12)
        XCTAssertEqual(HistogramPlot.absoluteHeightMixHalfWidth, 0.4, accuracy: 1e-12)
        // The committed knee is the final scanned value from `local/REPORT.md`.
        XCTAssertEqual(HistogramPlot.absoluteHeightKnee, 0.0085, accuracy: 1e-12,
                       "提交的 knee 必须等于 REPORT 扫描表的最终值")
        XCTAssertFalse(HistogramPlot.flatSparseFloor, "606 reverse gate must be off in the app")
        XCTAssertFalse(HistogramPlot.relativeToPeak, "598 reverse gate must be off in the app")
        XCTAssertFalse(HistogramPlot.hidesSparseBins, "605 reverse gate must be off in the app")
    }

    // MARK: - ② 621: below the mix the curve is exactly linear

    func testBelowTheMixIsExactlyLinear() {
        let knee = HistogramPlot.absoluteHeightKnee
        let c = curveConstants(knee: knee)
        let upper = knee * exp(-c.sigma)
        var slope: Double?
        for i in 1...16 {
            let p = upper * Double(i) / 16.0
            let h = HistogramPlot.absoluteHeight(p)
            let expected = c.minimum + c.q * (p / knee)
            XCTAssertEqual(h, expected, accuracy: 1e-12, "linear at p = \(p)")
            let s = (h - c.minimum) / p
            if let slope {
                XCTAssertEqual(s, slope, accuracy: 1e-9, "equal p step, equal h step at p = \(p)")
            } else {
                slope = s
            }
            XCTAssertEqual(s, c.q / knee, accuracy: 1e-9, "slope must be q / knee")
        }
        print(String(format: "621 LINEAR 16 points in (0, knee·e^-σ], slope %.9f",
                     slope ?? 0))
    }

    // MARK: - ③ 621: above the mix the curve is exactly exponential

    func testAboveTheMixIsExactlyExponential() {
        let knee = HistogramPlot.absoluteHeightKnee
        let c = curveConstants(knee: knee)
        let start = knee * exp(c.sigma)

        for h in [0.72, 0.75, 0.80, 0.85, 0.90, 0.95, 0.99] {
            let p = knee * exp((h - c.C) / c.B)
            XCTAssertGreaterThanOrEqual(p, start, "probe h=\(h) must sit above the mix")
            let back = HistogramPlot.absoluteHeight(p)
            XCTAssertEqual(back, h, accuracy: 1e-9, "p(h) inversion at h = \(h)")
        }

        let step = 0.05
        let heights = (0...4).map { 0.75 + Double($0) * step }
        let shares = heights.map { h in knee * exp((h - c.C) / c.B) }
        let expectedRatio = exp(step / c.B)
        print(String(format: "621 EXP step %.3f ratio %.9f (exp(Δh/B) %.9f)",
                     step, shares[1] / shares[0], expectedRatio))
        for i in 0..<(shares.count - 1) {
            XCTAssertEqual(shares[i + 1] / shares[i], expectedRatio, accuracy: 1e-9,
                           "equal height step must multiply the share by one constant")
        }
    }

    // MARK: - ④ 621: smooth C1 junctions, monotone over the whole drawn domain

    func testTheMixIsSmoothAndCentered() {
        let knee = HistogramPlot.absoluteHeightKnee
        let c = curveConstants(knee: knee)
        let sigma = c.sigma
        let delta = 0.01

        func hx(_ x: Double) -> Double {
            HistogramPlot.absoluteHeight(knee * exp(x))
        }

        // Left junction x = −σ: linear segment meets the mix.
        let leftSlope = (hx(-sigma) - hx(-sigma - delta)) / delta
        let leftMixSlope = (hx(-sigma + delta) - hx(-sigma)) / delta
        let leftRel = abs(leftMixSlope - leftSlope) / max(abs(leftSlope), abs(leftMixSlope))
        // Right junction x = +σ: the mix meets the exponential segment.
        let rightMixSlope = (hx(sigma) - hx(sigma - delta)) / delta
        let rightSlope = (hx(sigma + delta) - hx(sigma)) / delta
        let rightRel = abs(rightSlope - rightMixSlope) / max(abs(rightSlope), abs(rightMixSlope))
        print(String(format: "621 SMOOTH left slopes %.9f vs %.9f (rel %.4f)  "
                     + "right slopes %.9f vs %.9f (rel %.4f)",
                     leftSlope, leftMixSlope, leftRel,
                     rightSlope, rightMixSlope, rightRel))
        XCTAssertLessThanOrEqual(leftRel, 0.02, "x = −σ 左右斜率不一致")
        XCTAssertLessThanOrEqual(rightRel, 0.02, "x = +σ 左右斜率不一致")

        // Value continuity: each segment's formula agrees with `absoluteHeight` at both junctions.
        let leftP = knee * exp(-sigma)
        let linearAtLeft = c.minimum + c.q * exp(-sigma)
        do {
            let actual = HistogramPlot.absoluteHeight(leftP)
            let mix = mixFormula(x: -sigma, knee: knee)
            XCTAssertEqual(actual, linearAtLeft, accuracy: 1e-9, "linear value at x = −σ")
            XCTAssertEqual(mix, linearAtLeft, accuracy: 1e-9, "mix value at x = −σ")
            XCTAssertEqual(actual, mix, accuracy: 1e-9, "continuity at x = −σ")
        }
        let rightP = knee * exp(sigma)
        do {
            let actual = HistogramPlot.absoluteHeight(rightP)
            let expValue = c.C + c.B * sigma
            let mix = mixFormula(x: sigma, knee: knee)
            XCTAssertEqual(actual, expValue, accuracy: 1e-9, "exponential value at x = +σ")
            XCTAssertEqual(mix, expValue, accuracy: 1e-9, "mix value at x = +σ")
            XCTAssertEqual(actual, mix, accuracy: 1e-9, "continuity at x = +σ")
        }

        // 400 logarithmically spaced samples from 1e-6 to 1.
        let maxStep = 0.03
        var previous: Double?
        var maxJump = 0.0
        for i in 0..<400 {
            let p = pow(10.0, -6.0 + 6.0 * Double(i) / 399.0)
            let height = HistogramPlot.absoluteHeight(p)
            if let previous {
                XCTAssertGreaterThanOrEqual(height, previous - 1e-12,
                                            "height dipped at p = \(p)")
                XCTAssertLessThanOrEqual(height - previous, maxStep,
                                         "jump \(height - previous) at p = \(p)")
                maxJump = max(maxJump, height - previous)
            }
            XCTAssertLessThanOrEqual(height, 1.0, "height above the plot at p = \(p)")
            previous = height
        }
        print(String(format: "621 MONOTONE 400 log points, max step %.6f (bound %.3f)",
                     maxJump, maxStep))
    }

    // MARK: - ⑤ 598 regression: one stacked bin must not shrink the others

    /// Two samples differ **only** in one bin (10 % vs 40 % of 1000 samples). Every unchanged bin
    /// must have the same y in both; the 40 % bin is `h(0.4)` on the 621 curve, not 1.0.
    ///
    /// This is the reverse-gate target: with `HistogramPlot.relativeToPeak = true` the 10 % channel
    /// is normalised by 100 and the 40 % channel by 400, so the unchanged 100-count bins jump from
    /// their absolute height to a quarter and the equality below goes red.
    func testAStackedBinStillDoesNotShrinkTheOthers() {
        var base: [Int: Int] = [10: 100]
        for bin in 20...29 { base[bin] = 100 }          // 100 + 9×100 = 1000 samples
        var stacked: [Int: Int] = [10: 400]
        for bin in 20...25 { stacked[bin] = 100 }       // 400 + 6×100 = 1000 samples

        let axis = HistogramAxis(plot: plot)
        let totalSamples = 1000
        let basePoints = points(channel(base), totalSamples: totalSamples, axis: axis)
        let stackedPoints = points(channel(stacked), totalSamples: totalSamples, axis: axis)

        // Every bin the two samples share unchanged.
        for bin in 20...25 {
            XCTAssertEqual(basePoints[bin + 1].y, stackedPoints[bin + 1].y, accuracy: 1e-9,
                           "bin \(bin)：10 % 与 40 % 的样本里计数相同，y 必须逐个相等")
        }
        // The empty bins are at the baseline in both, too.
        for bin in 30..<binCount {
            XCTAssertEqual(basePoints[bin + 1].y, stackedPoints[bin + 1].y, accuracy: 1e-9)
        }

        func height(_ points: [CGPoint], _ bin: Int) -> Double {
            Double((axis.plot.maxY - points[bin + 1].y) / axis.plot.height)
        }
        XCTAssertEqual(height(stackedPoints, 10), HistogramPlot.absoluteHeight(0.4), accuracy: 1e-9,
                       "40 % 的柱子是 621 的 h(0.4)，不是 1.0")
        XCTAssertLessThan(height(stackedPoints, 10), 0.95)
        XCTAssertEqual(height(basePoints, 10), HistogramPlot.absoluteHeight(0.1), accuracy: 1e-9,
                       "10 % 的柱子是 621 的 h(0.1)")
    }

    // MARK: - ⑥ reverse gates: 605 flat floor/log and pre-605 cutoff

    /// The app never sets `flatSparseFloor`. `true` must restore 605 exactly (flat 0.03 floor, old
    /// `1 + 0.10·log2 p`), which makes the 621 anchor/linear/exponential tests fail by construction.
    func testTheFlatSparseFloorGateRestores605() {
        let previous = HistogramPlot.flatSparseFloor
        defer { HistogramPlot.flatSparseFloor = previous }
        HistogramPlot.flatSparseFloor = true

        XCTAssertEqual(HistogramPlot.absoluteHeight(0.5), 0.900, accuracy: 1e-9)
        XCTAssertEqual(HistogramPlot.absoluteHeight(pow(2, -9)), 0.100, accuracy: 1e-9,
                       "605 draws 2^-9 at 0.10, so the 621 anchor test would be red")
        XCTAssertEqual(HistogramPlot.absoluteHeight(0.0005), 0.030, accuracy: 1e-12,
                       "605's flat floor, so the 621 linear-segment test would be red")
        XCTAssertEqual(HistogramPlot.absoluteHeight(0), 0, accuracy: 1e-12)
    }

    /// The 605 reverse gate is still available too: it restores the pre-605 "below 0.1 % is not
    /// drawn" cut-off. The app never sets it.
    func testTheHideSparseBinsGateRestoresTheOldCutoff() {
        let previous = HistogramPlot.hidesSparseBins
        defer { HistogramPlot.hidesSparseBins = previous }
        HistogramPlot.hidesSparseBins = true

        XCTAssertEqual(HistogramPlot.absoluteHeight(1.0 / 700_000.0), 0, accuracy: 1e-12)
        XCTAssertEqual(HistogramPlot.absoluteHeight(0.0005), 0, accuracy: 1e-12)
    }

    /// A single pixel in 700 000 is still above the floor and remains visible on both segments.
    func testASinglePixelBinIsVisibleOnBothSegments() {
        let total = 700_000
        let ratio = 1.0 / Double(total)
        let expected = HistogramPlot.absoluteHeight(ratio)
        XCTAssertGreaterThanOrEqual(expected, HistogramPlot.absoluteHeightMin)
        XCTAssertGreaterThan(expected, 0)

        let axis = HistogramAxis(plot: plot)
        let codePoints = points(channel([128: 1]), totalSamples: total, axis: axis)
        XCTAssertEqual(drawnHeight(codePoints, at: 128, axis: axis), expected, accuracy: 1e-12)
        XCTAssertEqual(drawnHeight(codePoints, at: 129, axis: axis), 0, accuracy: 1e-12)

        let tailBin = Histogram.hdrBinCount - 1
        let tailPoints = points(channel([:], hdr: [tailBin: 1]), totalSamples: total, axis: axis)
        XCTAssertEqual(drawnHeight(tailPoints, at: binCount + tailBin, axis: axis), expected,
                       accuracy: 1e-12, "the same curve and floor apply to the HDR tail")
    }

    // MARK: - ⑦ area on real pictures (demo library)

    /// The 621 area measurement, printed so the report can quote it: a knee scan through the real
    /// Swift curve (`HistogramPlot.height(_:knee:)`), then the committed curve. `N = 256` SDR
    /// columns, the same denominator the old 598 test used (the tail is empty for nearly every
    /// still). The demo library is live, so the medians are asserted as ranges, not pinned values.
    func testTheAreaAfter621Rescaling() throws {
        let rows = try demoHistogramRows()
        XCTAssertGreaterThanOrEqual(rows.count, 8,
                                    "demo 库至少要有 8 张带直方图记录的真实图片，实际 \(rows.count)")
        guard rows.count >= 8 else { return }

        var table: [(name: String, channels: [[Double]])] = []
        for row in rows {
            guard let bins = decodeBins(row.bins) else { continue }
            guard let areas = channelAreas(bins) else { continue }
            table.append((row.filename, areas))
        }
        XCTAssertGreaterThanOrEqual(table.count, 8, "可解码的直方图记录不足 8 张")
        guard table.count >= 8 else { return }
        print("621 AREA rows \(table.count)")

        func imageArea(_ channels: [[Double]], _ height: (Double) -> Double) -> Double {
            let areas = channels.map { ratios in ratios.reduce(0) { $0 + height($1) } / Double(ratios.count) }
            return areas.reduce(0, +) / Double(areas.count)
        }

        let first16 = Array(table.prefix(16))

        // At least five knee candidates. The scan uses the real Swift curve, not a fit.
        for knee in [0.006, 0.007, 0.008, 0.0085, 0.009, 0.010] {
            let all = median(table.map { imageArea($0.channels) { HistogramPlot.height($0, knee: knee) } })
            let m16 = median(first16.map { imageArea($0.channels) { HistogramPlot.height($0, knee: knee) } })
            var nonzero = 0
            var inBand = 0
            for row in table {
                for ratios in row.channels {
                    for p in ratios where p > 0 {
                        nonzero += 1
                        let h = HistogramPlot.height(p, knee: knee)
                        if h >= 0.60 && h < 0.70 { inBand += 1 }
                    }
                }
            }
            let mass = nonzero > 0 ? Double(inBand) / Double(nonzero) : 0
            print(String(format: "621 AREA knee %.4f  all-median %.4f  first16-median %.4f  "
                         + "mass[0.60,0.70) %.4f  h(knee) %.6f",
                         knee, all, m16, mass, HistogramPlot.height(knee, knee: knee)))
        }

        // Also exercise the array-based area helper directly.
        let directAll = median(table.map { row in
            row.channels.map { HistogramPlot.area($0, knee: HistogramPlot.absoluteHeightKnee) }
                .reduce(0, +) / Double(row.channels.count)
        })
        let newAll = median(table.map { imageArea($0.channels, HistogramPlot.absoluteHeight) })
        let new16 = median(first16.map { imageArea($0.channels, HistogramPlot.absoluteHeight) })
        print(String(format: "621 AREA committed knee %.4f  all-median %.4f  first16-median %.4f  "
                     + "(array area %.4f)",
                     HistogramPlot.absoluteHeightKnee, newAll, new16, directAll))
        for row in table {
            let new = imageArea(row.channels, HistogramPlot.absoluteHeight)
            print(String(format: "621 AREA %-30@ %.4f", row.name as NSString, new))
        }

        XCTAssertEqual(newAll, directAll, accuracy: 1e-12)
        XCTAssertGreaterThanOrEqual(new16, 0.28, "前 16 张的中位数要落在 0.28…0.32")
        XCTAssertLessThanOrEqual(new16, 0.32, "前 16 张的中位数要落在 0.28…0.32")
        XCTAssertGreaterThanOrEqual(newAll, 0.25, "全量中位数要落在 0.25…0.35")
        XCTAssertLessThanOrEqual(newAll, 0.35, "全量中位数要落在 0.25…0.35")
    }

    // MARK: - demo library access

    private struct StoredRow {
        let filename: String
        let bins: Data
    }

    /// One newest `asset_histograms` row per live asset, read with the `sqlite3` tool the other
    /// library-reading suites already use (no write, no migration, no `Catalog` handle). Both v1
    /// and v2 blobs share the same layout (`4-byte metaLength + plist + 8 × 256 Int32 LE`), so the
    /// query accepts every live version.
    private func demoHistogramRows() throws -> [StoredRow] {
        let library = NSString(string: "~/Documents/photons-demo.photonslibrary/library.db")
            .expandingTildeInPath
        guard FileManager.default.isReadableFile(atPath: library) else {
            throw XCTSkip("photons-demo library not present")
        }
        let sql = """
        SELECT a.filename, hex(h.bins) FROM asset_histograms h
          JOIN assets a ON a.id = h.asset_id
         WHERE h.rowid = (SELECT MAX(rowid) FROM asset_histograms x WHERE x.asset_id = h.asset_id)
           AND a.deleted = 0
         ORDER BY a.filename;
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [library, sql]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        var rows: [StoredRow] = []
        for line in (String(data: data, encoding: .utf8) ?? "").split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 1)
            guard parts.count == 2, let bytes = Data(hex: String(parts[1])) else { continue }
            rows.append(StoredRow(filename: String(parts[0]), bins: bytes))
        }
        return rows
    }

    /// The 534 blob: `[UInt32 metaLength][binary plist][8 × 256 Int32 little-endian]`. Only the bin
    /// block is needed here; the plist carries metadata and is skipped.
    private func decodeBins(_ data: Data) -> [Int32]? {
        guard data.count > 4 else { return nil }
        let metaLength = data.withUnsafeBytes {
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
        }
        let values = 8 * 256
        guard metaLength > 0, data.count == 4 + metaLength + values * 4 else { return nil }
        let base = 4 + metaLength
        return data.withUnsafeBytes { raw in
            (0..<values).map {
                Int32(littleEndian: raw.loadUnaligned(fromByteOffset: base + $0 * 4,
                                                      as: Int32.self))
            }
        }
    }

    /// The three colour channels' **SDR** ratios (`N = 256`); channels with no samples are skipped,
    /// matching the 598 area test.
    private func channelAreas(_ values: [Int32]) -> [[Double]]? {
        var channels: [[Double]] = []
        for channel in 0..<3 {
            let start = channel * 512
            let sdr = (0..<256).map { Double(values[start + $0]) }
            let tail = (0..<256).map { Double(values[start + 256 + $0]) }
            let total = sdr.reduce(0, +) + tail.reduce(0, +)
            guard total > 0 else { continue }
            channels.append(sdr.map { $0 / total })
        }
        return channels.isEmpty ? nil : channels
    }

    // MARK: - calibration helpers

    private func median(_ xs: [Double]) -> Double {
        let sorted = xs.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle]
            : (sorted[middle - 1] + sorted[middle]) / 2
    }
}

private extension Data {
    /// `hex(bins)` from `sqlite3` → bytes.
    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        self = data
    }
}
