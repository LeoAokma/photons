import XCTest
@testable import PhotonsHDRMerge

final class HDRMergeEngineTests: XCTestCase {
    private let W = 160
    private let H = 120

    // A1
    func testExposureRatioAndRadiance() throws {
        let scene = SynthScene(seed: 1)
        let ks: [Float] = [0.25, 1.0, 4.0]
        let frames = ks.enumerated().map { i, k in
            testFrameCount(w: W, h: H, k: k, clip: 12.0, scene: scene, noise: true, seed: UInt64(i + 1))
        }
        let engine = HDRMergeEngine()
        let r = try engine.merge(frames, options: HDRMergeEngineOptions(align: false))
        XCTAssertEqual(r.referenceIndex, 1, "reference should be the middle exposure (k=1)")
        let truthEV = ks.map { Double(log2($0)) }
        for i in 0..<3 {
            XCTAssertLessThanOrEqual(abs(r.exposureEV[i] - truthEV[i]), 0.03,
                                     "frame \(i): ev \(r.exposureEV[i]), truth \(truthEV[i])")
        }
        var errs: [Float] = []
        for y in 0..<H {
            for x in 0..<W {
                let p = y * W + x
                let t = scene.rgb(Double(x) + 0.5, Double(y) + 0.5)
                let want = [t.0, t.1, t.2]
                for c in 0..<3 {
                    errs.append(testLog2Error(r.radiance[p * 3 + c], want[c]))
                }
            }
        }
        let med = testMedian(errs)
        print("A1 exposureEV=\(r.exposureEV) median |log2 err|=\(med)")
        XCTAssertLessThanOrEqual(med, 0.03, "median |log2 radiance error| \(med)")
    }

    // A2
    func testHighlightRecoveryFromShorterExposure() throws {
        let scene = SynthScene(seed: 1)
        let ks: [Float] = [0.02, 1.0, 4.0]
        let frames = ks.enumerated().map { i, k in
            testFrameCount(w: W, h: H, k: k, clip: 0.5, scene: scene,
                           noise: true, noiseScale: 10.0, seed: UInt64(i + 11), exif: true)
        }
        let engine = HDRMergeEngine()
        let r = try engine.merge(frames, options: HDRMergeEngineOptions(align: false))
        XCTAssertEqual(r.referenceIndex, 1)
        let clip = r.clipLevels[0]
        XCTAssertEqual(clip, 0.5, accuracy: 0.005)
        XCTAssertEqual(r.referenceIndex, 1)
        var relErrs: [Float] = []
        var ratios: [Float] = []
        var inR = 0
        // input order is sorted by brightness here (k=.25, 1, 4)
        for y in 0..<H {
            for x in 0..<W {
                let p = y * W + x
                let satBright = testMaxc(frames[2].rgb, p) >= 0.5 - 1e-4
                let satMid = testMaxc(frames[1].rgb, p) >= 0.5 - 1e-4
                let satDark = testMaxc(frames[0].rgb, p) >= 0.5 - 1e-4
                if satBright && !satMid && !satDark {
                    inR += 1
                    let t = scene.rgb(Double(x) + 0.5, Double(y) + 0.5)
                    let want = max(t.0, max(t.1, t.2))
                    let got = max(r.radiance[p * 3], max(r.radiance[p * 3 + 1], r.radiance[p * 3 + 2]))
                    let rel = abs(got - want) / max(want, 1e-6)
                    relErrs.append(rel)
                    ratios.append(got / max(want, 1e-6))
                }
            }
        }
        let frac = Float(inR) / Float(W * H)
        let medRel = testMedian(relErrs)
        let medRatio = testMedian(ratios)
        print("A2 region fraction=\(frac) pixels=\(inR) median rel err=\(medRel) median got/want=\(medRatio) clip=\(clip)")
        XCTAssertGreaterThanOrEqual(frac, 0.05, "saturated-only-in-bright region should be >=5% of pixels")
        XCTAssertLessThanOrEqual(medRel, 0.05, "highlight-recovery median relative error \(medRel)")
    }

    // A3
    func testOrderIndependenceAndDeterminism() throws {
        let scene = SynthScene(seed: 1)
        let ks: [Float] = [0.25, 1.0, 4.0]
        let frames = ks.enumerated().map { i, k in
            testFrameCount(w: W, h: H, k: k, clip: 12.0, scene: scene, noise: true, seed: UInt64(i + 1))
        }
        let engine = HDRMergeEngine()
        let opts = HDRMergeEngineOptions()
        let base = try engine.merge(frames, options: opts)
        let again = try engine.merge(frames, options: opts)
        XCTAssertEqual(base.radiance.map { $0.bitPattern }, again.radiance.map { $0.bitPattern },
                       "same input must produce bit-identical radiance")
        XCTAssertEqual(base.referenceIndex, again.referenceIndex)
        XCTAssertEqual(base.exposureEV.map { $0.bitPattern }, again.exposureEV.map { $0.bitPattern })

        let maxBase = base.radiance.reduce(Float(0)) { max($0, abs($1)) }
        let perms: [[Int]] = [[2, 0, 1], [1, 2, 0], [0, 2, 1]]
        for perm in perms {
            let permFrames = perm.map { frames[$0] }
            let r = try engine.merge(permFrames, options: opts)
            var maxDiff: Float = 0
            for i in 0..<r.radiance.count {
                maxDiff = max(maxDiff, abs(r.radiance[i] - base.radiance[i]))
            }
            XCTAssertLessThanOrEqual(maxDiff, 1e-6 * max(1, maxBase),
                                     "perm \(perm): radiance max diff \(maxDiff)")
            // per-frame results map back to the new input order
            let baseRef = base.referenceIndex
            XCTAssertEqual(perm[r.referenceIndex], baseRef, "perm \(perm): reference index mapping")
            for (newIdx, origIdx) in perm.enumerated() {
                XCTAssertEqual(r.exposureEV[newIdx], base.exposureEV[origIdx], accuracy: 1e-9,
                               "perm \(perm): EV mapping at \(newIdx)")
                let a = r.alignments[newIdx], b = base.alignments[origIdx]
                XCTAssertEqual(a.model, b.model)
                XCTAssertEqual(a.inliers, b.inliers)
                for k in 0..<9 {
                    XCTAssertEqual(a.matrix[k], b.matrix[k], accuracy: 1e-9,
                                   "perm \(perm): alignment mapping [\(k)]")
                }
            }
        }
    }

    // A4
    func testValidationAndCancellation() throws {
        let engine = HDRMergeEngine()
        let scene = SynthScene(seed: 1)
        let f = testFrameCount(w: 32, h: 24, k: 1, clip: 1, scene: scene)
        do {
            _ = try engine.merge([f])
            XCTFail("expected notEnoughFrames")
        } catch let e as HDRMergeError {
            XCTAssertEqual(e, .notEnoughFrames(1))
        }
        let f2 = testFrameCount(w: 31, h: 24, k: 1, clip: 1, scene: scene)
        do {
            _ = try engine.merge([f, f2])
            XCTFail("expected mismatchedSize")
        } catch let e as HDRMergeError {
            if case .mismatchedSize = e {} else { XCTFail("wrong error \(e)") }
        }
        var bad = f
        bad.rgb.removeLast()
        do {
            _ = try engine.merge([bad, f])
            XCTFail("expected invalidPixels")
        } catch let e as HDRMergeError {
            if case .invalidPixels = e {} else { XCTFail("wrong error \(e)") }
        }
        var neg = f
        neg.rgb[0] = -1
        do {
            _ = try engine.merge([neg, f])
            XCTFail("expected invalidPixels for negative")
        } catch let e as HDRMergeError {
            if case .invalidPixels = e {} else { XCTFail("wrong error \(e)") }
        }
        do {
            _ = try engine.merge([f, f], isCancelled: { true })
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            // ok
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
    }

    // A5
    func testClipNotHardcodedAndWeightsFadeNearClip() throws {
        let scene = SynthScene(seed: 1)
        let ks: [Float] = [0.8, 1.0, 1.15]
        let scaledClip: Float = 3.0
        // White level 3.0: scale the scene by 3 and clamp at 3.
        let frames = ks.enumerated().map { i, k in
            testFrameCount(w: W, h: H, k: k * 3.0, clip: scaledClip, scene: scene,
                           noise: true, noiseScale: 20.0, seed: UInt64(i + 21), exif: true)
        }
        let engine = HDRMergeEngine()
        let opts = HDRMergeEngineOptions(align: false)
        let r = try engine.merge(frames, options: opts)
        let clip = r.clipLevels[0]
        print("A5 clip=\(clip) clipLevels=\(r.clipLevels) exposureEV=\(r.exposureEV)")
        XCTAssertEqual(clip, 3.0, accuracy: 0.01, "estimated clip should follow the data (~3.0)")
        XCTAssertTrue(r.clipLevels.allSatisfy { abs($0 - clip) < 1e-6 })

        // Zero the saturated pixels of the brightest frame (input index 2, k=1.15).
        let brightIdx = 2
        var satMask = [Bool](repeating: false, count: W * H)
        for p in 0..<(W * H) {
            satMask[p] = testMaxc(frames[brightIdx].rgb, p) >= scaledClip - 1e-6
        }
        var zeroed = frames
        var zeroCount = 0
        for p in 0..<(W * H) where satMask[p] {
            zeroed[brightIdx].rgb[p * 3] = 0
            zeroed[brightIdx].rgb[p * 3 + 1] = 0
            zeroed[brightIdx].rgb[p * 3 + 2] = 0
            zeroCount += 1
        }
        let frac = Float(zeroCount) / Float(W * H)
        print("A5 zeroed fraction=\(frac)")
        XCTAssertGreaterThanOrEqual(frac, 0.02)
        let rz = try engine.merge(zeroed, options: opts)
        XCTAssertEqual(rz.clipLevels[0], 3.0, accuracy: 0.01)
        // Interior of the saturated region: every 3x3 neighbour was saturated and is zeroed.
        var maxRelDiff: Float = 0
        var compared = 0
        for y in 1..<(H - 1) {
            for x in 1..<(W - 1) {
                let p = y * W + x
                var allSat = true
                for dy in -1...1 {
                    for dx in -1...1 {
                        if !satMask[(y + dy) * W + (x + dx)] { allSat = false }
                    }
                }
                if !allSat { continue }
                compared += 1
                for c in 0..<3 {
                    let a = r.radiance[p * 3 + c], b = rz.radiance[p * 3 + c]
                    let d = abs(a - b) / max(1e-6, max(abs(a), abs(b)))
                    maxRelDiff = max(maxRelDiff, d)
                }
            }
        }
        print("A5 zeroed-saturated interior pixels=\(compared) max relative diff=\(maxRelDiff)")
        XCTAssertGreaterThan(compared, 100)
        XCTAssertLessThanOrEqual(maxRelDiff, 1e-4, "saturated pixels must not contribute")

        // Same input with a hardcoded clip of 1.0 would merge differently; clip≈3.0 is data-driven.
        let naive3 = testNaiveClipDifference(frames: frames, result: r, hardcodedClip: 3.0)
        let naive1 = testNaiveClipDifference(frames: frames, result: r, hardcodedClip: 1.0)
        print("A5 test-side merge with clip=3 mean rel diff=\(naive3) clip=1 mean rel diff=\(naive1)")
        XCTAssertLessThanOrEqual(naive3, 1e-5, "test-side clip=3 merge should reproduce the engine result")
        XCTAssertGreaterThan(naive1, 1e-3, "hardcoding clip=1.0 must visibly change the merge")
    }

    /// Test-side reproduction of the merge weights with a fixed clip; returns median relative
    /// difference against `result.radiance` over the image.
    private func testNaiveClipDifference(frames: [HDRMergeFrame], result: HDRMergeResult,
                                         hardcodedClip: Float) -> Float {
        let n = frames.count
        let w = frames[0].width, h = frames[0].height
        let ks = result.exposureEV.map { Float(pow(2.0, $0)) }
        let refPos = 1
        var diffs: [Float] = []
        func maxc(_ f: HDRMergeFrame, _ p: Int) -> Float {
            max(f.rgb[p * 3], max(f.rgb[p * 3 + 1], f.rgb[p * 3 + 2]))
        }
        // saturation maps (3x3 max)
        var sats: [[Float]] = []
        for i in 0..<n {
            var sm = [Float](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    var v: Float = 0
                    for dy in -1...1 {
                        for dx in -1...1 {
                            let xx = min(max(x + dx, 0), w - 1)
                            let yy = min(max(y + dy, 0), h - 1)
                            v = max(v, maxc(frames[i], yy * w + xx))
                        }
                    }
                    sm[y * w + x] = v
                }
            }
            sats.append(sm)
        }
        let clip = hardcodedClip
        for p in 0..<(w * h) {
            var acc = [0.0, 0.0, 0.0]
            var ws = 0.0
            let mr = maxc(frames[refPos], p)
            let bound: Float = mr >= 0.8 * clip ? mr / ks[refPos] : 0
            for i in 0..<n {
                let m = sats[i][p]
                var wt = ks[i] * (1 - hdrSmoothstep(0.8 * clip, 0.96 * clip, m))
                if i == 0 { wt += 1e-6 }
                if i == refPos { wt += 1e-9 }
                else if bound > 0 { wt *= hdrSmoothstep(0.35, 0.6, m / ks[i] / bound) }
                if wt <= 0 { continue }
                let inv = 1 / ks[i]
                for c in 0..<3 { acc[c] += Double(wt * frames[i].rgb[p * 3 + c] * inv) }
                ws += Double(wt)
            }
            for c in 0..<3 {
                let got = ws > 0 ? Float(acc[c] / ws) : frames[refPos].rgb[p * 3 + c]
                let want = result.radiance[p * 3 + c]
                diffs.append(abs(got - want) / max(1e-6, max(abs(got), abs(want))))
            }
        }
        let sum = diffs.reduce(Float(0), +)
        return sum / Float(max(1, diffs.count))
    }
}
