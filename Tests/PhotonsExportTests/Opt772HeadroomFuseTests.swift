import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 772 — `GainMapHEIC.resolvedHeadroom` fuses `peak` + `coarsePeak` into one block-row-parallel
/// scan for `.auto`, and skips `coarsePeak` entirely for `.manual`. Results must stay bit-identical
/// to the pre-fusion implementation (`peak` / `coarsePeak` + old resolved logic).
final class Opt772HeadroomFuseTests: XCTestCase {

    private var benchmarks: Bool { ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" }

    // MARK: - pre-772 reference

    private func refResolvedHeadroom(linear: LinearPixels,
                                     manual: HDRExport.Headroom) -> (peak: Double, used: Double) {
        let full = GainMapHEIC.peak(of: linear)
        let coarse = GainMapHEIC.coarsePeak(of: linear)
        let measured = max(1.0, min(full, coarse == 0 ? full : coarse))
        switch manual {
        case .auto: return (full, measured)
        case .manual(let value): return (full, max(1.0, value))
        }
    }

    // MARK: - fixtures

    private func synthetic(width: Int, height: Int, seed: Int = 0) -> LinearPixels {
        let palette: [Float] = [
            -0.5, -0.01, 0, 0.0001, 0.02, 0.25, 0.7, 1.0, 1.8, 4.5, 12.0, 64.0,
        ]
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let base = y * 7 + x * 3 + seed * 5
                rgba[o] = Float16(palette[(base * 5 + 1) % palette.count])
                rgba[o + 1] = Float16(palette[(base * 3 + 4) % palette.count])
                rgba[o + 2] = Float16(palette[(base * 7 + 2) % palette.count])
                rgba[o + 3] = Float16(1)
            }
        }
        return LinearPixels(width: width, height: height, rgba: rgba, primaries: .sRGB)
    }

    private func allZero(width: Int, height: Int) -> LinearPixels {
        LinearPixels(width: width, height: height,
                     rgba: [Float16](repeating: 0, count: width * height * 4),
                     primaries: .sRGB)
    }

    private func withHotspot(_ image: LinearPixels, x: Int, y: Int, value: Float) -> LinearPixels {
        var rgba = image.rgba
        let o = (y * image.width + x) * 4
        rgba[o] = Float16(value)
        rgba[o + 1] = Float16(value * 0.1)
        rgba[o + 2] = Float16(0)
        return LinearPixels(width: image.width, height: image.height, rgba: rgba, primaries: .sRGB)
    }

    // MARK: - bit-for-bit equivalence

    func testResolvedHeadroomBitIdenticalToReference() {
        let sizes: [(Int, Int)] = [(7, 5), (16, 9), (31, 24), (64, 33), (1, 1), (2, 2), (3, 3)]
        for (w, h) in sizes {
            let base = synthetic(width: w, height: h, seed: w + h)
            let hot = withHotspot(base, x: w - 1, y: h - 1, value: 37.5)
            let images: [(String, LinearPixels)] = [
                ("synthetic", base),
                ("hotspot", hot),
                ("zero", allZero(width: w, height: h)),
            ]
            for (name, image) in images {
                let gotAuto = GainMapHEIC.resolvedHeadroom(linear: image, manual: .auto)
                let refAuto = refResolvedHeadroom(linear: image, manual: .auto)
                XCTAssertEqual(gotAuto.peak.bitPattern, refAuto.peak.bitPattern,
                               "auto peak \(name) \(w)x\(h)")
                XCTAssertEqual(gotAuto.used.bitPattern, refAuto.used.bitPattern,
                               "auto used \(name) \(w)x\(h)")

                let gotManual = GainMapHEIC.resolvedHeadroom(linear: image, manual: .manual(4.0))
                let refManual = refResolvedHeadroom(linear: image, manual: .manual(4.0))
                XCTAssertEqual(gotManual.peak.bitPattern, refManual.peak.bitPattern,
                               "manual peak \(name) \(w)x\(h)")
                XCTAssertEqual(gotManual.used.bitPattern, refManual.used.bitPattern,
                               "manual used \(name) \(w)x\(h)")
                XCTAssertEqual(gotManual.peak.bitPattern, gotAuto.peak.bitPattern,
                               "manual still reports full peak \(name) \(w)x\(h)")
                XCTAssertEqual(gotManual.used, 4.0)

                let fused = GainMapHEIC.peaks(of: image)
                XCTAssertEqual(fused.full.bitPattern, GainMapHEIC.peak(of: image).bitPattern,
                               "fused full \(name) \(w)x\(h)")
                XCTAssertEqual(fused.coarse.bitPattern,
                               GainMapHEIC.coarsePeak(of: image).bitPattern,
                               "fused coarse \(name) \(w)x\(h)")
            }
        }
    }

    func testFusedPeaksMatchesOtherBlockSizes() {
        let sizes: [(Int, Int)] = [(7, 5), (16, 9), (31, 24), (64, 33), (13, 1), (1, 11)]
        for (w, h) in sizes {
            let image = synthetic(width: w, height: h, seed: w * 3 + h)
            for block in [1, 2, 3, 4, 5, 9] {
                let fused = GainMapHEIC.peaks(of: image, block: block)
                XCTAssertEqual(fused.full.bitPattern,
                               GainMapHEIC.peak(of: image).bitPattern,
                               "full block \(block) \(w)x\(h)")
                XCTAssertEqual(fused.coarse.bitPattern,
                               GainMapHEIC.coarsePeak(of: image, block: block).bitPattern,
                               "coarse block \(block) \(w)x\(h)")
            }
        }
    }

    func testManualPresetsClampAndAutoThreshold() {
        let image = synthetic(width: 16, height: 9, seed: 4)
        let ref = refResolvedHeadroom(linear: image, manual: .auto)
        XCTAssertEqual(ref.used, max(1.0, min(ref.peak, GainMapHEIC.coarsePeak(of: image) == 0
                                                       ? ref.peak : GainMapHEIC.coarsePeak(of: image))))
        for value in [-3.0, 0.0, 0.5, 1.0, 2.3, 16.0] {
            let got = GainMapHEIC.resolvedHeadroom(linear: image, manual: .manual(value))
            let expected = refResolvedHeadroom(linear: image, manual: .manual(value))
            XCTAssertEqual(got.peak.bitPattern, expected.peak.bitPattern)
            XCTAssertEqual(got.used.bitPattern, expected.used.bitPattern)
            XCTAssertEqual(got.used, max(1.0, value))
        }
    }

    func testEmptyImage() {
        let empty = LinearPixels(width: 0, height: 0, rgba: [], primaries: .sRGB)
        let fused = GainMapHEIC.peaks(of: empty)
        XCTAssertEqual(fused.full.bitPattern, 0.0.bitPattern)
        XCTAssertEqual(fused.coarse.bitPattern, 0.0.bitPattern)
        let auto = GainMapHEIC.resolvedHeadroom(linear: empty, manual: .auto)
        XCTAssertEqual(auto.peak.bitPattern, 0.0.bitPattern)
        XCTAssertEqual(auto.used, 1.0)
        let manual = GainMapHEIC.resolvedHeadroom(linear: empty, manual: .manual(4.297))
        XCTAssertEqual(manual.peak.bitPattern, 0.0.bitPattern)
        XCTAssertEqual(manual.used.bitPattern, (4.297 as Double).bitPattern)
    }

    // MARK: - benchmark gate (PHOTONS_BENCH=1)

    private func measure(_ body: () -> Void) -> Double {
        let t0 = DispatchTime.now().uptimeNanoseconds
        body()
        let t1 = DispatchTime.now().uptimeNanoseconds
        return Double(t1 - t0) / 1_000_000
    }

    private func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        return s[s.count / 2]
    }

    func testFusedHeadroomFasterThanTwoPass() {
        let w = 1200, h = 800
        let image = synthetic(width: w, height: h, seed: 1)
        // Warm up both paths.
        _ = refResolvedHeadroom(linear: image, manual: .auto)
        _ = GainMapHEIC.resolvedHeadroom(linear: image, manual: .auto)
        _ = refResolvedHeadroom(linear: image, manual: .manual(4.0))
        _ = GainMapHEIC.resolvedHeadroom(linear: image, manual: .manual(4.0))

        var oldAuto: [Double] = [], newAuto: [Double] = []
        var oldManual: [Double] = [], newManual: [Double] = []
        let rounds = 5
        for r in 0..<rounds {
            if r % 2 == 0 {
                oldAuto.append(measure { _ = self.refResolvedHeadroom(linear: image, manual: .auto) })
                newAuto.append(measure { _ = GainMapHEIC.resolvedHeadroom(linear: image, manual: .auto) })
                oldManual.append(measure { _ = self.refResolvedHeadroom(linear: image, manual: .manual(4.0)) })
                newManual.append(measure { _ = GainMapHEIC.resolvedHeadroom(linear: image, manual: .manual(4.0)) })
            } else {
                newAuto.append(measure { _ = GainMapHEIC.resolvedHeadroom(linear: image, manual: .auto) })
                oldAuto.append(measure { _ = self.refResolvedHeadroom(linear: image, manual: .auto) })
                newManual.append(measure { _ = GainMapHEIC.resolvedHeadroom(linear: image, manual: .manual(4.0)) })
                oldManual.append(measure { _ = self.refResolvedHeadroom(linear: image, manual: .manual(4.0)) })
            }
        }
        let oldAutoMs = median(oldAuto), newAutoMs = median(newAuto)
        let oldManualMs = median(oldManual), newManualMs = median(newManual)
        print(String(format: "Opt772 bench 1200x800 auto: old %.2f ms, new %.2f ms", oldAutoMs, newAutoMs))
        print(String(format: "Opt772 bench 1200x800 manual: old %.2f ms, new %.2f ms",
                     oldManualMs, newManualMs))
        if benchmarks {
            XCTAssertLessThan(newAutoMs, oldAutoMs, "fused auto scan must be faster than two passes")
            XCTAssertLessThan(newManualMs, oldManualMs, "manual must skip coarsePeak and be faster")
        }
    }
}
