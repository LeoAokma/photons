import XCTest
@testable import PhotonsHDRMerge

final class HDRMergeDeghostTests: XCTestCase {
    private let W = 520
    private let H = 390
    private let discCenter = (240.0, 195.0)
    private let discRadius = 54.0

    private func bgRGB(_ x: Double, _ y: Double) -> (Float, Float, Float) {
        let base = 0.085 + 0.018 * sin(0.09 * x + 0.11 * y) + 0.010 * sin(0.31 * x - 0.27 * y + 1.0)
        return (Float(base * 1.04), Float(base), Float(base * 0.94))
    }

    private func inStaticPatch(_ x: Double, _ y: Double) -> Bool {
        x >= 380.0 && y < 64.0
    }

    /// Three frames around `bg` (k={0.25,1,4}); optionally a bright disc only in the brightest frame.
    private func makeFrames(discInBright: Bool) -> [HDRMergeFrame] {
        let ks: [Float] = [1.0, 0.25, 4.0] // intentionally not in brightness order
        var out: [HDRMergeFrame] = []
        for (i, k) in ks.enumerated() {
            var rgb = [Float](repeating: 0, count: W * H * 3)
            for y in 0..<H {
                for x in 0..<W {
                    let px = Double(x) + 0.5, py = Double(y) + 0.5
                    var c = bgRGB(px, py)
                    if inStaticPatch(px, py) {
                        c = (0.30, 0.30, 0.30)
                    }
                    if discInBright && k == 4.0 {
                        let dx = px - discCenter.0, dy = py - discCenter.1
                        if dx * dx + dy * dy <= discRadius * discRadius {
                            c = (0.19, 0.19, 0.19)
                        }
                    }
                    let o = (y * W + x) * 3
                    rgb[o] = min(c.0 * k, 1.0)
                    rgb[o + 1] = min(c.1 * k, 1.0)
                    rgb[o + 2] = min(c.2 * k, 1.0)
                }
            }
            out.append(HDRMergeFrame(width: W, height: H, rgb: rgb))
        }
        return out
    }

    // C10
    func testDeghostLevelsReduceMovingGhost() throws {
        let frames = makeFrames(discInBright: true)
        let engine = HDRMergeEngine()
        let none = try engine.merge(frames, options: HDRMergeEngineOptions(align: false, deghost: .none))
        let low = try engine.merge(frames, options: HDRMergeEngineOptions(align: false, deghost: .low))
        let high = try engine.merge(frames, options: HDRMergeEngineOptions(align: false, deghost: .high))
        XCTAssertEqual(none.referenceIndex, 0, "k=1 frame (input 0) should be the reference")

        func errorInR(_ res: HDRMergeResult) -> Float {
            var errs: [Float] = []
            for y in 0..<H {
                for x in 0..<W {
                    let px = Double(x) + 0.5, py = Double(y) + 0.5
                    let dx = px - discCenter.0, dy = py - discCenter.1
                    if dx * dx + dy * dy <= discRadius * discRadius {
                        let t = bgRGB(px, py)
                        let want = max(t.0, max(t.1, t.2))
                        let p = (y * W + x) * 3
                        let got = max(res.radiance[p], max(res.radiance[p + 1], res.radiance[p + 2]))
                        errs.append(Float(abs(log2((Double(got) + 0.003) / (Double(want) + 0.003)))))
                    }
                }
            }
            return testMedian(errs)
        }
        let eNone = errorInR(none), eLow = errorInR(low), eHigh = errorInR(high)
        print("C10 region |log2 err|: none=\(eNone) low=\(eLow) high=\(eHigh)")
        XCTAssertGreaterThan(eNone, 0.2, "without deghosting the moving disc leaves a ghost (\(eNone))")
        XCTAssertLessThanOrEqual(eHigh, 0.06, "high deghost error \(eHigh)")
        XCTAssertLessThanOrEqual(eLow, eNone, "low must be monotonic <= none")

        guard let mask = high.ghostMask else {
            XCTFail("high deghost should return a ghost mask")
            return
        }
        XCTAssertEqual(mask.count, W * H)
        var inR = 0, inRHit = 0, outR = 0, outRHit = 0
        for y in 0..<H {
            for x in 0..<W {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                let dx = px - discCenter.0, dy = py - discCenter.1
                let inside = dx * dx + dy * dy <= discRadius * discRadius
                let m = mask[y * W + x]
                if inside {
                    inR += 1
                    if m >= 0.3 { inRHit += 1 }
                } else {
                    outR += 1
                    if m >= 0.3 { outRHit += 1 }
                }
            }
        }
        let hitFrac = Float(inRHit) / Float(inR)
        let falsePos = Float(outRHit) / Float(outR)
        print("C10 mask inR>=0.3 frac=\(hitFrac) outsideR false-positive=\(falsePos) regionFrac=\(Float(inR)/Float(W*H))")
        XCTAssertGreaterThan(hitFrac, 0.5)
        XCTAssertLessThan(falsePos, 0.02)
        XCTAssertGreaterThanOrEqual(Float(inR) / Float(W * H), 0.04)
    }

    // C11
    func testReferenceNearClipProtection() throws {
        // Reference (k=1) sees a bright clipped patch R; the other frames see background there.
        let ks: [Float] = [1.0, 0.25, 4.0]
        let frames = ks.map { k -> HDRMergeFrame in
            var rgb = [Float](repeating: 0, count: W * H * 3)
            for y in 0..<H {
                for x in 0..<W {
                    let px = Double(x) + 0.5, py = Double(y) + 0.5
                    let dx = px - discCenter.0, dy = py - discCenter.1
                    let inR = dx * dx + dy * dy <= discRadius * discRadius
                    let base: (Float, Float, Float)
                    if inR && k == 1.0 {
                        base = (2.0, 2.0, 2.0) // clips to 1.0 in the reference
                    } else {
                        let b = bgRGB(px, py)
                        base = (b.0 * 0.7, b.1 * 0.7, b.2 * 0.7) // dark sky
                    }
                    let o = (y * W + x) * 3
                    rgb[o] = min(base.0 * k, 1.0)
                    rgb[o + 1] = min(base.1 * k, 1.0)
                    rgb[o + 2] = min(base.2 * k, 1.0)
                }
            }
            return HDRMergeFrame(width: W, height: H, rgb: rgb)
        }
        let engine = HDRMergeEngine()
        let r = try engine.merge(frames, options: HDRMergeEngineOptions(align: false, deghost: .none))
        XCTAssertNil(r.ghostMask)
        let ref = frames[0]
        var ratios: [Float] = []
        for y in 0..<H {
            for x in 0..<W {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                let dx = px - discCenter.0, dy = py - discCenter.1
                if dx * dx + dy * dy <= (discRadius - 6) * (discRadius - 6) {
                    let p = y * W + x
                    let got = max(r.radiance[p * 3], max(r.radiance[p * 3 + 1], r.radiance[p * 3 + 2]))
                    let refV = max(ref.rgb[p * 3], max(ref.rgb[p * 3 + 1], ref.rgb[p * 3 + 2]))
                    ratios.append(got / max(refV, 1e-6))
                }
            }
        }
        let minRatio = ratios.min() ?? 0
        let medRatio = testMedian(ratios)
        print("C11 reference near-clip protection: min ratio=\(minRatio) median=\(medRatio) clip=\(r.clipLevels[0]) ref=\(r.referenceIndex)")
        XCTAssertGreaterThanOrEqual(minRatio, 0.9, "clipped reference highlight must survive (no black hole)")
    }

    // C12
    func testDeghostNoneIsNilMaskAndDeterministic() throws {
        let frames = makeFrames(discInBright: true)
        let engine = HDRMergeEngine()
        let none = try engine.merge(frames, options: HDRMergeEngineOptions(align: false, deghost: .none))
        XCTAssertNil(none.ghostMask)
        let opts = HDRMergeEngineOptions(align: false, deghost: .high)
        let a = try engine.merge(frames, options: opts)
        let b = try engine.merge(frames, options: opts)
        guard let ma = a.ghostMask, let mb = b.ghostMask else {
            XCTFail("high deghost must return ghost masks")
            return
        }
        XCTAssertEqual(ma.map { $0.bitPattern }, mb.map { $0.bitPattern }, "ghost mask must be bitwise deterministic")
        XCTAssertEqual(a.radiance.map { $0.bitPattern }, b.radiance.map { $0.bitPattern })
    }
}
