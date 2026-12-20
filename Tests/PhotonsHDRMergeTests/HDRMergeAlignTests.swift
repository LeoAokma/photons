import XCTest
@testable import PhotonsHDRMerge

final class HDRMergeAlignTests: XCTestCase {
    private let W = 256
    private let H = 192

    private func cornerError(_ m: [Double], _ expected: [Double], w: Int, h: Int) -> Double {
        let corners: [(Double, Double)] = [(0, 0), (Double(w), 0), (Double(w), Double(h)), (0, Double(h))]
        var worst = 0.0
        for c in corners {
            let a = testApply3(m, c.0, c.1)
            let b = testApply3(expected, c.0, c.1)
            let d = ((a.0 - b.0) * (a.0 - b.0) + (a.1 - b.1) * (a.1 - b.1)).squareRoot()
            worst = max(worst, d)
        }
        return worst
    }

    private func medianLog2RadianceError(_ r: HDRMergeResult, scene: SynthScene,
                                         w: Int, h: Int, margin: Int) -> Float {
        var errs: [Float] = []
        for y in margin..<(h - margin) {
            for x in margin..<(w - margin) {
                let p = y * w + x
                let t = scene.rgb(Double(x) + 0.5, Double(y) + 0.5)
                let want = [t.0, t.1, t.2]
                for c in 0..<3 {
                    errs.append(testLog2Error(r.radiance[p * 3 + c], want[c], eps: 0.003))
                }
            }
        }
        return testMedian(errs)
    }

    // B6
    func testTranslationRecovered() throws {
        let scene = SynthScene(seed: 3)
        let dx1 = 13.0, dy1 = -7.0
        let dx2 = -9.0, dy2 = 7.0
        let fDark = testFrameCount(w: W, h: H, k: 0.25, clip: 12.0, inverse: { q0, q1 in (q0 - dx1, q1 - dy1) }, scene: scene)
        let fMid = testFrameCount(w: W, h: H, k: 1.0, clip: 12.0, scene: scene)
        let fBright = testFrameCount(w: W, h: H, k: 4.0, clip: 12.0, inverse: { q0, q1 in (q0 - dx2, q1 - dy2) }, scene: scene)
        let frames = [fDark, fMid, fBright]
        let engine = HDRMergeEngine()
        let r = try engine.merge(frames, options: HDRMergeEngineOptions(align: true))
        XCTAssertEqual(r.referenceIndex, 1)
        // reference frame is identity
        XCTAssertEqual(r.alignments[1].model, "identity")
        XCTAssertEqual(r.alignments[1].inliers, 0)
        XCTAssertEqual(r.alignments[1].matrix, HDRMergeAlignment.identityMatrix)

        let models: Set<String> = ["translation", "similarity", "homography"]
        let expected0 = [1.0, 0, dx1, 0, 1, dy1, 0, 0, 1]
        let expected2 = [1.0, 0, dx2, 0, 1, dy2, 0, 0, 1]
        XCTAssertTrue(models.contains(r.alignments[0].model), "dark model \(r.alignments[0].model)")
        XCTAssertTrue(models.contains(r.alignments[2].model), "bright model \(r.alignments[2].model)")
        let e0 = cornerError(r.alignments[0].matrix, expected0, w: W, h: H)
        let e2 = cornerError(r.alignments[2].matrix, expected2, w: W, h: H)
        XCTAssertLessThanOrEqual(e0, 0.5, "dark corner error \(e0) model=\(r.alignments[0].model) inliers=\(r.alignments[0].inliers) matches=\(r.alignments[0].matchCount)")
        XCTAssertLessThanOrEqual(e2, 0.5, "bright corner error \(e2) model=\(r.alignments[2].model) inliers=\(r.alignments[2].inliers)")

        let alignedMed = medianLog2RadianceError(r, scene: scene, w: W, h: H, margin: 30)
        let noAlign = try engine.merge(frames, options: HDRMergeEngineOptions(align: false))
        let unalignedMed = medianLog2RadianceError(noAlign, scene: scene, w: W, h: H, margin: 30)
        print("B6 aligned median |log2 err|=\(alignedMed) unaligned=\(unalignedMed) e0=\(e0) e2=\(e2) models=\(r.alignments.map { $0.model })")
        XCTAssertLessThanOrEqual(alignedMed, 0.03, "aligned radiance median error \(alignedMed)")
        XCTAssertGreaterThan(unalignedMed, 0.1, "unaligned radiance should be visibly worse (\(unalignedMed))")
    }

    // B7
    func testSimilarityRecovered() throws {
        let scene = SynthScene(seed: 5)
        let hSim = testSimilarityMatrix(angleDegrees: 1.2, scale: 1.01, tx: 6.0, ty: -4.0, w: W, h: H)
        let hInv = testInvert3(hSim)
        let fDark = testFrameCount(w: W, h: H, k: 0.25, clip: 12.0, inverse: { q0, q1 in testApply3(hInv, q0, q1) }, scene: scene)
        let fMid = testFrameCount(w: W, h: H, k: 1.0, clip: 12.0, scene: scene)
        let fBright = testFrameCount(w: W, h: H, k: 4.0, clip: 12.0, scene: scene)
        let frames = [fDark, fMid, fBright]
        let engine = HDRMergeEngine()
        let r = try engine.merge(frames, options: HDRMergeEngineOptions(align: true))
        XCTAssertEqual(r.referenceIndex, 1)
        XCTAssertEqual(r.alignments[1].model, "identity")
        let a = r.alignments[0]
        print("B7 model=\(a.model) inliers=\(a.inliers) matches=\(a.matchCount) rms=\(a.rmsPixels)")
        XCTAssertTrue(a.model == "similarity" || a.model == "homography", "model \(a.model) should be similarity/homography")
        XCTAssertGreaterThanOrEqual(a.inliers, 8)
        let err = cornerError(a.matrix, hSim, w: W, h: H)
        XCTAssertLessThanOrEqual(err, 0.5, "similarity corner error \(err), matrix \(a.matrix)")
        let med = medianLog2RadianceError(r, scene: scene, w: W, h: H, margin: 36)
        print("B7 median |log2 err|=\(med) cornerErr=\(err)")
        XCTAssertLessThanOrEqual(med, 0.04, "similarity radiance median error \(med)")
    }

    // B8
    func testIdentityForUnrelatedOrBadMatch() throws {
        let sceneA = SynthScene(seed: 101)
        let sceneB = SynthScene(seed: 7777)
        let fA = testFrameCount(w: W, h: H, k: 0.25, clip: 12.0, scene: sceneA)
        let fB = testFrameCount(w: W, h: H, k: 1.0, clip: 12.0, scene: sceneB)
        let engine = HDRMergeEngine()
        let r = try engine.merge([fA, fB], options: HDRMergeEngineOptions(align: true))
        // whichever is the non-reference must fall back to identity
        var nonRef = 0
        for i in 0..<2 where i != r.referenceIndex { nonRef = i }
        let a = r.alignments[nonRef]
        print("B8 ref=\(r.referenceIndex) nonRef model=\(a.model) inliers=\(a.inliers) matches=\(a.matchCount)")
        XCTAssertEqual(a.model, "identity")
        XCTAssertEqual(a.inliers, 0)
        XCTAssertEqual(a.matrix, HDRMergeAlignment.identityMatrix)
        XCTAssertEqual(r.radiance.count, W * H * 3)
        XCTAssertTrue(r.radiance.allSatisfy { $0.isFinite })
    }

    // B9
    func testAlignDisabledKeepsIdentity() throws {
        let scene = SynthScene(seed: 3)
        let f0 = testFrameCount(w: W, h: H, k: 0.25, clip: 12.0, inverse: { q0, q1 in (q0 - 13, q1 + 7) }, scene: scene)
        let f1 = testFrameCount(w: W, h: H, k: 1.0, clip: 12.0, scene: scene)
        let f2 = testFrameCount(w: W, h: H, k: 4.0, clip: 12.0, inverse: { q0, q1 in (q0 + 9, q1 - 7) }, scene: scene)
        let engine = HDRMergeEngine()
        let r = try engine.merge([f0, f1, f2], options: HDRMergeEngineOptions(align: false))
        for (i, a) in r.alignments.enumerated() {
            XCTAssertEqual(a.model, "identity", "frame \(i)")
            XCTAssertEqual(a.inliers, 0, "frame \(i)")
            XCTAssertEqual(a.matchCount, 0, "frame \(i)")
            XCTAssertEqual(a.matrix, HDRMergeAlignment.identityMatrix, "frame \(i)")
        }
        XCTAssertTrue(r.radiance.allSatisfy { $0.isFinite })
    }
}
