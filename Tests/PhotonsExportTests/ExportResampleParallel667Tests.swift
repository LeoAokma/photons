import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 667 — Lanczos3 resampling's horizontal and vertical passes run per-row in parallel and must
/// stay bit-identical to the serial 644 implementation.
final class ExportResampleParallel667Tests: XCTestCase {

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

    // MARK: - independent serial reference (644 kernel + taps formulas verbatim)

    private static func referenceKernel(_ x: Double) -> Double {
        if x == 0 { return 1 }
        let ax = abs(x)
        guard ax < 3 else { return 0 }
        let px = Double.pi * x
        return (sin(px) / px) * (sin(px / 3) / (px / 3))
    }

    private static func referenceTaps(dst: Int, srcSize: Int, dstSize: Int) -> [(Int, Double)] {
        let center = (Double(dst) + 0.5) * Double(srcSize) / Double(dstSize) - 0.5
        let base = Int(center.rounded(.down))
        var result: [(Int, Double)] = []
        var sum = 0.0
        for i in (base - 2)...(base + 3) {
            let weight = referenceKernel(Double(i) - center)
            guard weight != 0 else { continue }
            let clamped = min(max(i, 0), srcSize - 1)
            result.append((clamped, weight))
            sum += weight
        }
        if sum != 0 {
            result = result.map { ($0.0, $0.1 / sum) }
        }
        return result
    }

    private func serialReference(_ image: DisplayImage, tw: Int, th: Int) -> DisplayImage {
        let w = image.width, h = image.height
        let src = image.rgba
        var horizontal = [Double](repeating: 0, count: h * tw * 4)
        for y in 0..<h {
            for x in 0..<tw {
                let xs = Self.referenceTaps(dst: x, srcSize: w, dstSize: tw)
                let o = (y * tw + x) * 4
                var r = 0.0, g = 0.0, b = 0.0, a = 0.0
                for (sx, weight) in xs {
                    let i = (y * w + sx) * 4
                    r += Double(src[i]) * weight
                    g += Double(src[i + 1]) * weight
                    b += Double(src[i + 2]) * weight
                    a += Double(src[i + 3]) * weight
                }
                horizontal[o] = r; horizontal[o + 1] = g
                horizontal[o + 2] = b; horizontal[o + 3] = a
            }
        }
        var out = [Float16](repeating: 0, count: tw * th * 4)
        for y in 0..<th {
            let ys = Self.referenceTaps(dst: y, srcSize: h, dstSize: th)
            for x in 0..<tw {
                let o = (y * tw + x) * 4
                var r = 0.0, g = 0.0, b = 0.0, a = 0.0
                for (sy, weight) in ys {
                    let i = (sy * tw + x) * 4
                    r += horizontal[i] * weight
                    g += horizontal[i + 1] * weight
                    b += horizontal[i + 2] * weight
                    a += horizontal[i + 3] * weight
                }
                out[o] = Float16(min(max(r, 0), 1))
                out[o + 1] = Float16(min(max(g, 0), 1))
                out[o + 2] = Float16(min(max(b, 0), 1))
                out[o + 3] = Float16(min(max(a, 0), 1))
            }
        }
        return DisplayImage(width: tw, height: th, rgba: out,
                            primaries: image.primaries, bitDepth: image.bitDepth,
                            linear: image.linear)
    }

    // MARK: - 1. determinism across repeated runs

    func testDeterministicBitIdenticalAcrossRuns() {
        let image = randomImage(width: 40, height: 24, seed: 0x0667_0040_0024_0001)
        let run1 = DisplayResample.fitLongEdge(image, to: 20, allowUpscale: false,
                                               method: .lanczos3)
        let run2 = DisplayResample.fitLongEdge(image, to: 20, allowUpscale: false,
                                               method: .lanczos3)
        XCTAssertEqual(run1.width, 20)
        XCTAssertEqual(run1.height, 12)
        XCTAssertEqual(run2.width, run1.width)
        XCTAssertEqual(run2.height, run1.height)
        XCTAssertEqual(run1.rgba.count, run2.rgba.count)
        for i in 0..<run1.rgba.count {
            XCTAssertEqual(run1.rgba[i].bitPattern, run2.rgba[i].bitPattern, "rgba[\(i)]")
        }
        print("667.1 deterministic · \(run1.rgba.count) rgba halfs bit-identical across 2 runs")
    }

    // MARK: - 2. matches serial reference on small fixture

    func testMatchesSerialReferenceOnSmallFixture() {
        let image = randomImage(width: 16, height: 12, seed: 0x0667_0016_0012_0002)
        let out = DisplayResample.fitLongEdge(image, to: 8, allowUpscale: false,
                                              method: .lanczos3)
        XCTAssertEqual(out.width, 8)
        XCTAssertEqual(out.height, 6)
        let ref = serialReference(image, tw: out.width, th: out.height)

        var maxDiff = 0.0
        var bitsDiffer = 0
        for i in 0..<out.rgba.count {
            maxDiff = max(maxDiff, abs(Double(out.rgba[i]) - Double(ref.rgba[i])))
            if out.rgba[i].bitPattern != ref.rgba[i].bitPattern { bitsDiffer += 1 }
        }
        print(String(format: "667.2 serial reference · rgba max|Δ| %.8f · bitsDiffer %d",
                     maxDiff, bitsDiffer))
        XCTAssertEqual(bitsDiffer, 0,
                       "rgba must be bit-identical to serial reference (max|Δ| \(maxDiff))")
    }

    // MARK: - 3. large fixture edges / finiteness / timing

    func testLargeFixturePreservesSizeAndIsFinite() {
        let w = 512, h = 256
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            let v = Double(y) / Double(h - 1)
            for x in 0..<w {
                let o = (y * w + x) * 4
                let base: Double
                if x < w / 2 {
                    base = 0.12 + 0.10 * (Double(x) / Double(w / 2 - 1))
                } else {
                    base = 0.70 + 0.20 * (Double(x - w / 2) / Double(w - w / 2 - 1))
                }
                rgba[o] = Float16(min(max(base + 0.1 * v, 0), 1))
                rgba[o + 1] = Float16(min(max(base, 0), 1))
                rgba[o + 2] = Float16(min(max(base * 0.5 + 0.25 * v, 0), 1))
                rgba[o + 3] = Float16(1)
            }
        }
        let image = DisplayImage(width: w, height: h, rgba: rgba,
                                 primaries: .displayP3, bitDepth: 8)
        let start = Date()
        let out = DisplayResample.fitLongEdge(image, to: 256, allowUpscale: false,
                                              method: .lanczos3)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(out.width, 256)
        XCTAssertEqual(out.height, 128)
        XCTAssertEqual(out.rgba.count, 256 * 128 * 4)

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
        print(String(format: "667.3 large %dx%d → %dx%d · %.3f s · meanDiff %.4f · nonFinite %d · outOfRange %d · alphaBad %d",
                     w, h, out.width, out.height, elapsed, meanDiff, nonFinite, outOfRange, alphaBad))
        XCTAssertEqual(nonFinite, 0, "all values must be finite")
        XCTAssertEqual(outOfRange, 0, "all values must be in [0, 1]")
        XCTAssertEqual(alphaBad, 0, "alpha must stay 1")
        XCTAssertGreaterThan(meanDiff, 0.3, "hard edge must preserve strong left/right contrast")
        XCTAssertEqual(out.primaries, image.primaries)
        XCTAssertEqual(out.bitDepth, image.bitDepth)
    }
}
