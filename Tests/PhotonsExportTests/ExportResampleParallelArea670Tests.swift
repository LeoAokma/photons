import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 670 — `.area` resampling runs per-row in parallel and must stay bit-identical to the serial
/// implementation.
final class ExportResampleParallelArea670Tests: XCTestCase {

    private struct LCG {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
    }

    private func randomImage(width: Int, height: Int, seed: UInt64) -> DisplayImage {
        var rng = LCG(state: seed)
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let o = i * 4
            for c in 0..<3 { rgba[o + c] = Float16(rng.next()) }
            rgba[o + 3] = Float16(1)
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 8)
    }

    // MARK: - independent serial reference (area formula verbatim)

    private static func clip(_ v: Double) -> Float16 {
        Float16(min(max(v, 0), 4))
    }

    private func serialReference(_ image: DisplayImage, tw: Int, th: Int) -> DisplayImage {
        let w = image.width, h = image.height
        let src = image.rgba
        var out = [Float16](repeating: 0, count: tw * th * 4)
        for y in 0..<th {
            let y0 = Int(Double(y) * Double(h) / Double(th))
            let y1 = min(h, max(y0 + 1, Int((Double(y + 1) * Double(h) / Double(th)).rounded(.up))))
            for x in 0..<tw {
                let x0 = Int(Double(x) * Double(w) / Double(tw))
                let x1 = min(w, max(x0 + 1, Int((Double(x + 1) * Double(w) / Double(tw)).rounded(.up))))
                var r = 0.0, g = 0.0, b = 0.0, a = 0.0
                for sy in y0..<y1 {
                    var i = (sy * w + x0) * 4
                    for _ in x0..<x1 {
                        r += Double(src[i]); g += Double(src[i + 1])
                        b += Double(src[i + 2]); a += Double(src[i + 3])
                        i += 4
                    }
                }
                let n = Double((y1 - y0) * (x1 - x0))
                let o = (y * tw + x) * 4
                out[o] = Self.clip(r / n); out[o + 1] = Self.clip(g / n)
                out[o + 2] = Self.clip(b / n); out[o + 3] = Self.clip(a / n)
            }
        }
        return DisplayImage(width: tw, height: th, rgba: out,
                            primaries: image.primaries, bitDepth: image.bitDepth)
    }

    // MARK: - 1. determinism across repeated runs

    func testDeterministicBitIdenticalAcrossRuns() {
        let image = randomImage(width: 40, height: 24, seed: 0x0670_0040_0024_0001)
        let run1 = DisplayResample.fitLongEdge(image, to: 20, allowUpscale: false,
                                               method: .area)
        let run2 = DisplayResample.fitLongEdge(image, to: 20, allowUpscale: false,
                                               method: .area)
        XCTAssertEqual(run1.width, 20)
        XCTAssertEqual(run1.height, 12)
        XCTAssertEqual(run2.width, run1.width)
        XCTAssertEqual(run2.height, run1.height)
        XCTAssertEqual(run1.rgba.count, run2.rgba.count)
        for i in 0..<run1.rgba.count {
            XCTAssertEqual(run1.rgba[i].bitPattern, run2.rgba[i].bitPattern, "rgba[\(i)]")
        }
        XCTAssertNil(run1.linear)
        print("670.1 deterministic · \(run1.rgba.count) rgba halfs bit-identical across 2 runs")
    }

    // MARK: - 2. matches serial reference on small fixture

    func testMatchesSerialReferenceOnSmallFixture() {
        let image = randomImage(width: 23, height: 17, seed: 0x0670_0023_0017_0002)
        let out = DisplayResample.fitLongEdge(image, to: 13, allowUpscale: false,
                                              method: .area)
        XCTAssertEqual(out.width, 13)
        XCTAssertEqual(out.height, 10)
        let ref = serialReference(image, tw: out.width, th: out.height)

        var maxDiff = 0.0
        var bitsDiffer = 0
        for i in 0..<out.rgba.count {
            maxDiff = max(maxDiff, abs(Double(out.rgba[i]) - Double(ref.rgba[i])))
            if out.rgba[i].bitPattern != ref.rgba[i].bitPattern { bitsDiffer += 1 }
        }
        print(String(format: "670.2 serial reference · rgba max|Δ| %.8f · bitsDiffer %d",
                     maxDiff, bitsDiffer))
        XCTAssertEqual(bitsDiffer, 0,
                       "rgba must be bit-identical to serial reference (max|Δ| \(maxDiff))")
    }

    // MARK: - 3. large fixture edges / finiteness / timing

    func testLargeFixturePreservesSizeAndIsFinite() {
        let w = 1024, h = 512
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            let v = Double(y) / Double(h - 1)
            for x in 0..<w {
                let o = (y * w + x) * 4
                let base: Double
                if x < w / 2 {
                    base = 0.20 + 0.05 * (Double(x) / Double(w / 2 - 1))
                } else {
                    base = 0.80 + 0.05 * (Double(x - w / 2) / Double(w - w / 2 - 1))
                }
                rgba[o] = Float16(min(max(base + 0.02 * v, 0), 1))
                rgba[o + 1] = Float16(min(max(base, 0), 1))
                rgba[o + 2] = Float16(min(max(base * 0.5 + 0.02 * v, 0), 1))
                rgba[o + 3] = Float16(1)
            }
        }
        let image = DisplayImage(width: w, height: h, rgba: rgba,
                                 primaries: .displayP3, bitDepth: 8)
        let start = Date()
        let out = DisplayResample.fitLongEdge(image, to: 400, allowUpscale: false,
                                              method: .area)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(out.width, 400)
        XCTAssertEqual(out.height, 200)
        XCTAssertEqual(out.rgba.count, 400 * 200 * 4)

        var nonFinite = 0
        var outOfRange = 0
        var alphaBad = 0
        var leftSum = 0.0, rightSum = 0.0
        var leftCount = 0, rightCount = 0
        for y in 0..<out.height {
            for x in 0..<out.width {
                let o = (y * out.width + x) * 4
                for c in 0..<4 {
                    let v = Double(out.rgba[o + c])
                    if !v.isFinite { nonFinite += 1 }
                    if v < 0 || v > 1 { outOfRange += 1 }
                }
                if out.rgba[o + 3] != Float16(1) { alphaBad += 1 }
                if x < out.width / 2 {
                    leftSum += Double(out.rgba[o]); leftCount += 1
                } else {
                    rightSum += Double(out.rgba[o]); rightCount += 1
                }
            }
        }
        let meanDiff = rightSum / Double(rightCount) - leftSum / Double(leftCount)
        print(String(format: "670.3 large %dx%d → %dx%d · %.3f s · meanDiff %.4f · nonFinite %d · outOfRange %d · alphaBad %d",
                     w, h, out.width, out.height, elapsed, meanDiff, nonFinite, outOfRange, alphaBad))
        XCTAssertEqual(nonFinite, 0, "all values must be finite")
        XCTAssertEqual(outOfRange, 0, "all values must be in [0, 1]")
        XCTAssertEqual(alphaBad, 0, "alpha must stay 1")
        XCTAssertGreaterThan(meanDiff, 0.4, "hard edge must preserve strong left/right contrast")
        XCTAssertEqual(out.primaries, image.primaries)
        XCTAssertEqual(out.bitDepth, image.bitDepth)
        XCTAssertNil(out.linear)
    }
}
