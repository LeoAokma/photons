import XCTest
import AppKit
import Foundation
import PhotonsCore
import PhotonsUI

/// 598 — a histogram bin's height is an **absolute share of the sample**, not a fraction of the
/// tallest bin. 614 reshaped that mapping to the owner's two-thirds contract: the lower 2/3 of
/// the plot is linear in the pixel share, and only the upper 1/3 compresses exponentially.
/// With `p_knee` the share at height 2/3:
///
///     h(0) = 0
///     0 < p ≤ p_knee:   h = 0.01 + (2/3 − 0.01)·(p / p_knee)
///     p_knee < p < 1:   h = 2/3  + (1/3)·log(p / p_knee) / log(1 / p_knee)
///     p ≥ 1:            h = 1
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

    // MARK: - ① 614: anchors

    /// `p = 0 → 0`, `p ≥ 1 → 1`, the `p → 0+` limit is `absoluteHeightMin`, and the two segments
    /// meet at height 2/3:
    ///
    ///     h(p_knee) = 2/3   h(√p_knee) = 5/6   h(p_knee^(3/4)) = 3/4
    ///
    /// (from `p = p_knee·(1/p_knee)^(3h−2)`: `h = 3/4 ⇒ p = p_knee^(3/4)`). The four probe heights
    /// (`0.5 / 2^-9 / 2^-5 / 0.001`) are printed for `local/REPORT.md`.
    func testTheNewAnchors() {
        XCTAssertEqual(HistogramPlot.absoluteHeight(0), 0, accuracy: 1e-12)
        XCTAssertEqual(HistogramPlot.absoluteHeight(1), 1, accuracy: 1e-12)
        XCTAssertEqual(HistogramPlot.absoluteHeight(2), 1, accuracy: 1e-12)

        let knee = HistogramPlot.absoluteHeightKnee
        let tiny = HistogramPlot.absoluteHeight(1e-6)
        print(String(format: "614 ANCHOR p=1e-6  h=%.9f (min %.4f)", tiny,
                     HistogramPlot.absoluteHeightMin))
        XCTAssertEqual(tiny, HistogramPlot.absoluteHeightMin, accuracy: 0.002,
                       "p → 0+ 极限应为 absoluteHeightMin")

        let atKnee = HistogramPlot.absoluteHeight(knee)
        let atRoot = HistogramPlot.absoluteHeight(sqrt(knee))
        let atQuarter = HistogramPlot.absoluteHeight(pow(knee, 3.0 / 4.0))
        print(String(format: "614 ANCHOR h(knee)=%.12f  h(sqrt knee)=%.12f  h(knee^3/4)=%.12f",
                     atKnee, atRoot, atQuarter))
        XCTAssertEqual(atKnee, 2.0 / 3.0, accuracy: 1e-9, "h(p_knee) = 2/3")
        XCTAssertEqual(atRoot, 5.0 / 6.0, accuracy: 1e-9, "h(√p_knee) = 5/6")
        XCTAssertEqual(atQuarter, 3.0 / 4.0, accuracy: 1e-9, "h(p_knee^(3/4)) = 3/4")
        XCTAssertEqual(HistogramPlot.absoluteHeightTop, 2.0 / 3.0, accuracy: 1e-12)

        for p in [0.5, pow(2.0, -9.0), pow(2.0, -5.0), 0.001] as [Double] {
            print(String(format: "614 PROBE p=%.9f  h=%.9f", p, HistogramPlot.absoluteHeight(p)))
        }

        // The committed knee is the final scanned value from `local/REPORT.md`.
        XCTAssertEqual(HistogramPlot.absoluteHeightKnee, 0.005, accuracy: 1e-12,
                       "提交的 knee 必须等于 REPORT 扫描表的最终值")
        XCTAssertFalse(HistogramPlot.flatSparseFloor, "606 reverse gate must be off in the app")
        XCTAssertFalse(HistogramPlot.relativeToPeak, "598 reverse gate must be off in the app")
        XCTAssertFalse(HistogramPlot.hidesSparseBins, "605 reverse gate must be off in the app")
    }

    // MARK: - ② 614: the lower two thirds are linear

    /// On `(0, knee)` the height is `0.01 + (2/3 − 0.01)·(p / knee)`. The "minimum" is the `p → 0+`
    /// limit (0.01), not the `p == 0` empty-bin height (which stays 0 so the background has no
    /// bottom line). `(h(p) − 0.01) / p` is the same slope for all points: equal `p` steps give
    /// equal height steps.
    func testBelowTwoThirdsIsLinear() {
        let knee = HistogramPlot.absoluteHeightKnee
        let top = 2.0 / 3.0
        let minimum = 0.01
        var slope: Double?
        for i in 1...16 {
            let p = knee * Double(i) / 17.0
            let h = HistogramPlot.absoluteHeight(p)
            let expected = minimum + (top - minimum) * (p / knee)
            XCTAssertEqual(h, expected, accuracy: 1e-12, "linear at p = \(p)")
            let s = (h - minimum) / p
            if let slope {
                XCTAssertEqual(s, slope, accuracy: 1e-9, "equal p step, equal h step at p = \(p)")
            } else {
                slope = s
            }
        }
        print(String(format: "614 LINEAR 16 points in (0, knee), slope %.9f",
                     slope ?? 0))
    }

    // MARK: - ③ 614: the upper third is exponential

    /// Above 2/3, `p(h) = knee·(1/knee)^(3h−2)` inverts to `h`. A constant height step Δh multiplies
    /// the required pixel share by the same factor `knee^(-3·Δh)`: for Δh = 1/12 that is
    /// `knee^(-1/4)`, i.e. adding the same height to the bar always multiplies the pixel count by
    /// the same number.
    func testAboveTwoThirdsIsExponential() {
        let knee = HistogramPlot.absoluteHeightKnee
        for h in [2.0 / 3.0 + 0.02, 0.7, 0.75, 0.8, 0.9, 0.98] {
            let p = knee * pow(1.0 / knee, 3.0 * h - 2.0)
            let back = HistogramPlot.absoluteHeight(p)
            XCTAssertEqual(back, h, accuracy: 1e-9, "p(h) inversion at h = \(h)")
        }

        let heights = (0...4).map { 2.0 / 3.0 + Double($0) / 12.0 }
        let shares = heights.map { h in knee * pow(1.0 / knee, 3.0 * h - 2.0) }
        let expectedRatio = pow(knee, -3.0 / 12.0)
        print(String(format: "614 EXP step 1/12 ratio %.9f (knee^-1/4 %.9f)",
                     shares[1] / shares[0], expectedRatio))
        for i in 0..<(shares.count - 1) {
            XCTAssertEqual(shares[i + 1] / shares[i], expectedRatio, accuracy: 1e-9,
                           "equal height step must multiply the share by one constant")
        }
    }

    // MARK: - ④ 614: monotone over the whole drawn domain

    /// 400 logarithmically spaced samples from 1e-6 to 1. Heights must be non-decreasing, never
    /// exceed 1, and stay free of a visible seam at the knee. The `p = 0 → first non-zero` step is
    /// deliberately excluded: an empty bin is not drawn at all.
    ///
    /// **The step bound is 0.03.** One log-grid step multiplies `p` by `10^(6/399) ≈ 1.0352`; on the
    /// linear segment the largest step is therefore at most
    /// `0.6567 × (1.0352 − 1) ≈ 0.0232`, so 0.03 still catches a real seam at the knee rather than
    /// loosening the guard.
    func testMonotoneOnTheWholeDomain() {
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
        print(String(format: "614 MONOTONE 400 log points, max step %.6f (bound %.3f)",
                     maxJump, maxStep))
    }

    // MARK: - ⑤ 598 regression: one stacked bin must not shrink the others

    /// Two samples differ **only** in one bin (10 % vs 40 % of 1000 samples). Every unchanged bin
    /// must have the same y in both; the 40 % bin is `h(0.4)` on the 614 curve, not 1.0.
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
                       "40 % 的柱子是 614 的 h(0.4)，不是 1.0")
        XCTAssertLessThan(height(stackedPoints, 10), 0.95)
        XCTAssertEqual(height(basePoints, 10), HistogramPlot.absoluteHeight(0.1), accuracy: 1e-9,
                       "10 % 的柱子是 614 的 h(0.1)")
    }

    // MARK: - ⑥ 606 reverse gate: put 605's flat floor + old log back

    /// The app never sets `flatSparseFloor`. `true` must restore 605 exactly (flat 0.03 floor, old
    /// `1 + 0.10·log2 p`), which makes ① and ② fail by construction.
    func testTheFlatSparseFloorGateRestores605() {
        let previous = HistogramPlot.flatSparseFloor
        defer { HistogramPlot.flatSparseFloor = previous }
        HistogramPlot.flatSparseFloor = true

        XCTAssertEqual(HistogramPlot.absoluteHeight(0.5), 0.900, accuracy: 1e-9)
        XCTAssertEqual(HistogramPlot.absoluteHeight(pow(2, -9)), 0.100, accuracy: 1e-9,
                       "605 draws 2^-9 at 0.10, so the 614 anchor test would be red")
        XCTAssertEqual(HistogramPlot.absoluteHeight(0.0005), 0.030, accuracy: 1e-12,
                       "605's flat floor, so the 614 linear-segment test would be red")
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

    /// The 614 area measurement, printed so the report can quote it: the 606 before-reference line
    /// (hard-coded, print only), then a knee scan through the real Swift curve
    /// (`HistogramPlot.area(_:knee:)`), then the committed curve. `N = 256` SDR columns, the same
    /// denominator the old 598 test used (the tail is empty for nearly every still).
    func testTheAreaAfter614Rescaling() throws {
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
        print("614 AREA rows \(table.count)")

        func imageArea(_ channels: [[Double]], _ height: (Double) -> Double) -> Double {
            let areas = channels.map { ratios in ratios.reduce(0) { $0 + height($1) } / Double(ratios.count) }
            return areas.reduce(0, +) / Double(areas.count)
        }

        let first16 = Array(table.prefix(16))
        print("606 AREA reference (print only): 281-median 0.3355  first16-median 0.3089")

        // At least five knee candidates. The scan uses the real Swift curve, not a fit.
        for knee in [0.004, 0.005, 0.006, 0.007, 0.008] {
            let all = median(table.map { imageArea($0.channels) { HistogramPlot.height($0, knee: knee) } })
            let m16 = median(first16.map { imageArea($0.channels) { HistogramPlot.height($0, knee: knee) } })
            print(String(format: "614 AREA knee %.4f  all-median %.4f  first16-median %.4f  "
                         + "h(0.001) %.6f  h(2^-5) %.6f  h(0.5) %.6f",
                         knee, all, m16, HistogramPlot.height(0.001, knee: knee),
                         HistogramPlot.height(pow(2, -5), knee: knee),
                         HistogramPlot.height(0.5, knee: knee)))
        }

        // Also exercise the array-based area helper directly.
        let directAll = median(table.map { row in
            row.channels.map { HistogramPlot.area($0, knee: HistogramPlot.absoluteHeightKnee) }
                .reduce(0, +) / Double(row.channels.count)
        })
        let newAll = median(table.map { imageArea($0.channels, HistogramPlot.absoluteHeight) })
        let new16 = median(first16.map { imageArea($0.channels, HistogramPlot.absoluteHeight) })
        print(String(format: "614 AREA committed knee %.4f  all-median %.4f  first16-median %.4f  "
                     + "(array area %.4f)",
                     HistogramPlot.absoluteHeightKnee, newAll, new16, directAll))
        for row in table {
            let new = imageArea(row.channels, HistogramPlot.absoluteHeight)
            print(String(format: "614 AREA %-30@ %.4f", row.name as NSString, new))
        }

        XCTAssertEqual(newAll, directAll, accuracy: 1e-12)
        XCTAssertEqual(newAll, 0.3606, accuracy: 0.02,
                       "全量 \(table.count) 张的 614 面积中位数")
        XCTAssertGreaterThanOrEqual(new16, 0.28, "前 16 张的中位数要落在 0.28…0.32")
        XCTAssertLessThanOrEqual(new16, 0.32, "前 16 张的中位数要落在 0.28…0.32")
    }

    // MARK: - demo library access

    private struct StoredRow {
        let filename: String
        let bins: Data
    }

    /// One newest `asset_histograms` row per live asset, read with the `sqlite3` tool the other
    /// library-reading suites already use (no write, no migration, no `Catalog` handle).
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
           AND a.deleted = 0 AND h.storage_version = 1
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
