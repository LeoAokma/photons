import Foundation
import Swift

// HDR merge engine: validate → order by brightness → align (features + RANSAC + Lanczos warp)
// → estimate clip → exposure ratios → deghost → saturation-weighted merge → remap to input order.

private let hdrMaxPixels = 120_000_000
private let hdrLn2 = log(2.0)

public final class HDRMergeEngine: @unchecked Sendable {
    public init() {}

    public func merge(_ frames: [HDRMergeFrame],
                      options: HDRMergeEngineOptions = HDRMergeEngineOptions(),
                      progress: (@Sendable (String) -> Void)? = nil,
                      isCancelled: (@Sendable () -> Bool)? = nil) throws -> HDRMergeResult {
        // 1. validation
        if frames.count < 2 {
            throw HDRMergeError.notEnoughFrames(frames.count)
        }
        let w = frames[0].width
        let h = frames[0].height
        for f in frames where f.width != w || f.height != h {
            throw HDRMergeError.mismatchedSize("expected \(w)x\(h), got \(f.width)x\(f.height)")
        }
        if w <= 0 || h <= 0 {
            throw HDRMergeError.tooManyPixels("frame dimensions must be positive: \(w)x\(h)")
        }
        let (pixelCount, overflow) = w.multipliedReportingOverflow(by: h)
        if overflow || pixelCount > hdrMaxPixels {
            throw HDRMergeError.tooManyPixels("\(w)x\(h) exceeds the \(hdrMaxPixels) pixel limit")
        }
        for (idx, f) in frames.enumerated() {
            if f.rgb.count != pixelCount * 3 {
                throw HDRMergeError.invalidPixels("frame \(idx) has \(f.rgb.count) floats, expected \(pixelCount * 3)")
            }
            for v in f.rgb {
                if !v.isFinite || v < 0 {
                    throw HDRMergeError.invalidPixels("frame \(idx) contains a non-finite or negative value (\(v))")
                }
            }
        }
        try checkCancelled(isCancelled)

        let n = frames.count
        let pixelTotal = pixelCount
        let images = frames.map { RGBImage(width: $0.width, height: $0.height, flat: $0.rgb) }

        // EXIF (only when every frame has all three positive values)
        var exifEvInput: [Double]? = nil
        var allExif = true
        var tmpExif = [Double](repeating: 0, count: n)
        for (i, f) in frames.enumerated() {
            guard let t = f.exposureTime, let iso = f.iso, let fn = f.fNumber,
                  t > 0, iso > 0, fn > 0 else {
                allExif = false
                break
            }
            tmpExif[i] = log2(t * iso / (fn * fn))
        }
        var exifActive = false
        if allExif {
            exifEvInput = tmpExif
            var lo = tmpExif[0], hi = tmpExif[0]
            for v in tmpExif {
                if v < lo { lo = v }
                if v > hi { hi = v }
            }
            exifActive = (hi - lo) > 0.1
        }

        // preliminary global clip (for median-luma ordering only)
        var preClips: [Float] = []
        preClips.reserveCapacity(n)
        for img in images {
            let m = hdrP999Maxc(img, valid: nil, w: w, h: h)
            preClips.append(m)
        }
        let preClip = max(preClips.max() ?? 0, 1e-12)

        progress?("Analysing exposures")
        var mediansInput = [Float](repeating: 0, count: n)
        var brightnessInput = [Double](repeating: 0, count: n)
        var fingerprints = [Double](repeating: 0, count: n)
        for i in 0..<n {
            mediansInput[i] = hdrMedianLuma(images[i], clip: preClip)
            brightnessInput[i] = exifActive ? (exifEvInput?[i] ?? 0) : log2(Double(max(mediansInput[i], 1e-6)))
            var fp = 0.0
            let img = images[i]
            var p = 0
            while p < pixelTotal {
                fp += Double(img.r[p] + 2 * img.g[p] + 3 * img.b[p])
                p += 997
            }
            fingerprints[i] = fp
        }

        // ascending brightness; ties broken by content fingerprint, never by input position
        var inputOrder = Array(0..<n)
        inputOrder.sort { a, b in
            if brightnessInput[a] != brightnessInput[b] {
                return brightnessInput[a] < brightnessInput[b]
            }
            if fingerprints[a] != fingerprints[b] {
                return fingerprints[a] < fingerprints[b]
            }
            return a < b
        }

        let sortedImages = inputOrder.map { images[$0] }
        let sortedMedians = inputOrder.map { mediansInput[$0] }
        let sortedBrightness = inputOrder.map { brightnessInput[$0] }
        let sortedExifEv: [Double]? = exifEvInput.map { arr in inputOrder.map { arr[$0] } }
        let referencePos = n / 2
        let referenceInput = inputOrder[referencePos]

        try checkCancelled(isCancelled)

        // 2. alignment
        var alignmentsSorted = [HDRMergeAlignment](repeating: .identity(), count: n)
        var alignedImages = sortedImages
        var validMasks = Array(repeating: [Bool](repeating: true, count: pixelTotal), count: n)
        if options.align {
            progress?("Aligning")
            let g0 = 0.18 / max(sortedMedians[referencePos], 1e-6)
            let rel: [Float]
            if exifActive {
                rel = (0..<n).map { Float(pow(2.0, sortedBrightness[referencePos] - sortedBrightness[$0])) }
            } else {
                let mr = max(sortedMedians[referencePos], 1e-6)
                rel = (0..<n).map { mr / max(sortedMedians[$0], 1e-6) }
            }
            var feats: [HDRFeatures] = []
            var scales: [Double] = []
            feats.reserveCapacity(n)
            scales.reserveCapacity(n)
            let featureEdge = max(1, options.maxFeatureEdge)
            for i in 0..<n {
                try checkCancelled(isCancelled)
                let gain = g0 * rel[i]
                let (work, s) = hdrWorkImage(sortedImages[i], gain: gain, maxEdge: featureEdge)
                feats.append(hdrDetectFeatures(work, max: 1500))
                scales.append(s)
            }
            try checkCancelled(isCancelled)
            progress?("Aligning")
            for i in 0..<n where i != referencePos {
                try checkCancelled(isCancelled)
                let seed = options.seed ^ (UInt64(i + 1) &* 0x9E37_79B9_7F4A_7C15)
                let res = hdrAlignPair(refFeat: feats[referencePos], feat: feats[i],
                                       scale: scales[i], fullW: w, fullH: h, seed: seed)
                alignmentsSorted[i] = HDRMergeAlignment(model: res.model, matrix: res.h,
                                                       inliers: res.inliers, rmsPixels: res.rmsPixels,
                                                       matchCount: res.matchCount)
            }
            try checkCancelled(isCancelled)
            progress?("Resampling")
            for i in 0..<n where i != referencePos {
                if alignmentsSorted[i].model != "identity" {
                    try checkCancelled(isCancelled)
                    let (warped, v) = hdrWarpImage(sortedImages[i], h: alignmentsSorted[i].matrix)
                    alignedImages[i] = warped
                    validMasks[i] = v
                }
            }
            alignmentsSorted[referencePos] = .identity()
        }

        // 4. clip: max over frames of p99.9 of max-channel over valid pixels
        var clipValues: [Float] = []
        clipValues.reserveCapacity(n)
        for i in 0..<n {
            clipValues.append(hdrP999Maxc(alignedImages[i], valid: validMasks[i], w: w, h: h))
        }
        let clip = max(clipValues.max() ?? 0, 1e-12)

        // 3. exposure ratios between brightness-adjacent frames, chained to the reference
        progress?("Normalising exposures")
        var stepLn = [Double](repeating: 0, count: max(0, n - 1))
        for p in 0..<(n - 1) {
            try checkCancelled(isCancelled)
            let a = p, b = p + 1
            if let est = hdrLogRatio(alignedImages[a], validMasks[a], alignedImages[b], validMasks[b],
                                     clip: clip, w: w, h: h) {
                stepLn[p] = est
            } else if allExif, let exifEv = sortedExifEv {
                stepLn[p] = (exifEv[b] - exifEv[a]) * hdrLn2
            } else {
                let ratio = Double(sortedMedians[b]) / max(Double(sortedMedians[a]), 1e-6)
                stepLn[p] = log(max(ratio, 1e-6))
            }
        }
        var lnK = [Double](repeating: 0, count: n)
        lnK[referencePos] = 0
        if referencePos >= 1 {
            for p in stride(from: referencePos - 1, through: 0, by: -1) {
                lnK[p] = lnK[p + 1] - stepLn[p]
            }
        }
        if referencePos + 1 < n {
            for p in (referencePos + 1)..<n {
                lnK[p] = lnK[p - 1] + stepLn[p - 1]
            }
        }
        let kSorted = lnK.map { Float(exp($0)) }
        let evSorted = lnK.map { $0 / hdrLn2 }
        var evExifSorted: [Double]? = nil
        if let exifEv = sortedExifEv {
            let refEv = exifEv[referencePos]
            evExifSorted = exifEv.map { $0 - refEv }
        }

        // 5. deghost maps
        var ghostSmall: (maps: [Plane], fac: Int)? = nil
        if let params = HDRDeghostParams.of(options.deghost) {
            try checkCancelled(isCancelled)
            progress?("Deghosting")
            ghostSmall = hdrDeghostMaps(frames: alignedImages, valid: validMasks, k: kSorted,
                                        reference: referencePos, clip: clip, params: params,
                                        deghostEdge: options.deghostEdge)
        }

        // 6. merge
        try checkCancelled(isCancelled)
        progress?("Merging")
        var satMaps: [[Float]] = []
        satMaps.reserveCapacity(n)
        for i in 0..<n {
            satMaps.append(hdrSaturationMap(alignedImages[i]))
        }
        let refImg = alignedImages[referencePos]
        let kRef = kSorted[referencePos]
        var radiance = [Float](repeating: 0, count: pixelTotal * 3)
        let darkest = 0
        let s80 = 0.80 * clip
        let s96 = 0.96 * clip
        let facF = ghostSmall.map { Float($0.fac) } ?? 1
        for y in 0..<h {
            if isCancelled?() == true { throw CancellationError() }
            let row = y * w
            for x in 0..<w {
                let p = row + x
                let mr = hdrMaxc(refImg.r[p], refImg.g[p], refImg.b[p])
                let bound: Float = mr >= s80 ? mr / kRef : 0
                var acc0 = 0.0, acc1 = 0.0, acc2 = 0.0
                var ws = 0.0
                for i in 0..<n {
                    if !validMasks[i][p] { continue }
                    let img = alignedImages[i]
                    let v0 = img.r[p], v1 = img.g[p], v2 = img.b[p]
                    let m = satMaps[i][p]
                    var wt = kSorted[i] * (1.0 - hdrSmoothstep(s80, s96, m))
                    if i == darkest { wt += 1e-6 }
                    if i == referencePos {
                        wt += 1e-9
                    } else if bound > 0 {
                        wt *= hdrSmoothstep(0.35, 0.6, m / kSorted[i] / bound)
                    }
                    if i != referencePos, let gs = ghostSmall {
                        let gx = (Float(x) + 0.5) / facF
                        let gy = (Float(y) + 0.5) / facF
                        let g = hdrBilinearClamped(gs.maps[i].data, gs.maps[i].w, gs.maps[i].h, gx, gy)
                        wt *= (1.0 - g)
                    }
                    if !(wt > 0) { continue }
                    let inv = Float(1.0) / kSorted[i]
                    acc0 += Double(wt * v0 * inv)
                    acc1 += Double(wt * v1 * inv)
                    acc2 += Double(wt * v2 * inv)
                    ws += Double(wt)
                }
                let o = p * 3
                if ws > 0 {
                    radiance[o] = Float(acc0 / ws)
                    radiance[o + 1] = Float(acc1 / ws)
                    radiance[o + 2] = Float(acc2 / ws)
                } else {
                    radiance[o] = refImg.r[p]
                    radiance[o + 1] = refImg.g[p]
                    radiance[o + 2] = refImg.b[p]
                }
            }
        }

        // ghostMask (full-res union of non-reference masks)
        var ghostMaskOut: [Float]? = nil
        if let gs = ghostSmall {
            try checkCancelled(isCancelled)
            var gm = [Float](repeating: 0, count: pixelTotal)
            let f = Float(gs.fac)
            for y in 0..<h {
                let sy = (Float(y) + 0.5) / f
                let row = y * w
                for x in 0..<w {
                    let sx = (Float(x) + 0.5) / f
                    var v: Float = 0
                    for i in 0..<n where i != referencePos {
                        let map = gs.maps[i]
                        let g = hdrBilinearClamped(map.data, map.w, map.h, sx, sy)
                        if g > v { v = g }
                    }
                    gm[row + x] = v
                }
            }
            ghostMaskOut = gm
        }

        // remap per-frame results to the caller's input order
        var exposureEV = [Double](repeating: 0, count: n)
        var alignments = [HDRMergeAlignment](repeating: .identity(), count: n)
        for (p, idx) in inputOrder.enumerated() {
            exposureEV[idx] = evSorted[p]
            alignments[idx] = alignmentsSorted[p]
        }
        var exposureEVExif: [Double]? = nil
        if let evExif = evExifSorted {
            var arr = [Double](repeating: 0, count: n)
            for (p, idx) in inputOrder.enumerated() {
                arr[idx] = evExif[p]
            }
            exposureEVExif = arr
        }
        let clipLevels = [Float](repeating: clip, count: n)
        var report: [String] = []
        report.append("frames=\(n) reference=\(referenceInput) clip=\(clip)")
        for (p, idx) in inputOrder.enumerated() {
            let a = alignments[idx]
            report.append("frame \(idx): pos=\(p) ev=\(evSorted[p]) align=\(a.model) inliers=\(a.inliers) matches=\(a.matchCount)")
        }
        progress?("Done")
        return HDRMergeResult(width: w, height: h, radiance: radiance,
                              referenceIndex: referenceInput,
                              exposureEV: exposureEV, exposureEVExif: exposureEVExif,
                              alignments: alignments, clipLevels: clipLevels,
                              ghostMask: ghostMaskOut, report: report)
    }

    private func checkCancelled(_ isCancelled: (@Sendable () -> Bool)?) throws {
        if isCancelled?() == true { throw CancellationError() }
    }
}

// MARK: - Helpers

/// p99.9 of max-channel over valid pixels of an image.
func hdrP999Maxc(_ img: RGBImage, valid: [Bool]?, w: Int, h: Int) -> Float {
    let n = w * h
    var vals: [Float] = []
    vals.reserveCapacity(n)
    if let v = valid {
        for p in 0..<n where v[p] {
            vals.append(hdrMaxc(img.r[p], img.g[p], img.b[p]))
        }
    } else {
        for p in 0..<n {
            vals.append(hdrMaxc(img.r[p], img.g[p], img.b[p]))
        }
    }
    if vals.isEmpty { return 0 }
    vals.sort()
    let idx = min(vals.count - 1, max(0, Int(Double(vals.count - 1) * 0.999)))
    return vals[idx]
}

/// Median luminance of unsaturated (max-channel < 0.98·clip) pixels; padded step ≥100k samples.
func hdrMedianLuma(_ img: RGBImage, clip: Float) -> Float {
    let n = img.w * img.h
    if n == 0 { return clip }
    let step = max(1, n / 100_000)
    var vals: [Float] = []
    let limit = clip * 0.98
    var p = 0
    while p < n {
        if hdrMaxc(img.r[p], img.g[p], img.b[p]) < limit {
            vals.append(hdrLuma(img.r[p], img.g[p], img.b[p]))
        }
        p += step
    }
    if vals.isEmpty { return clip }
    vals.sort()
    return max(vals[vals.count / 2], 1e-6)
}

/// Median ln(green_b / green_a) over pixels well exposed in both frames (≥500 samples).
func hdrLogRatio(_ a: RGBImage, _ va: [Bool], _ b: RGBImage, _ vb: [Bool],
                 clip: Float, w: Int, h: Int) -> Double? {
    let len = w * h
    let step = max(1, len / 400_000)
    let lo = 0.04 * clip
    let hi = 0.8 * clip
    var vals: [Float] = []
    var i = 0
    while i < len {
        if va[i] && vb[i] {
            let pa0 = a.r[i], pa1 = a.g[i], pa2 = a.b[i]
            let pb0 = b.r[i], pb1 = b.g[i], pb2 = b.b[i]
            let ma = hdrMaxc(pa0, pa1, pa2)
            let mb = hdrMaxc(pb0, pb1, pb2)
            if ma >= lo && ma < hi && mb >= lo && mb < hi && pa1 > 0 && pb1 > 0 {
                vals.append(Float(log(Double(pb1) / Double(pa1))))
            }
        }
        i += step
    }
    if vals.count < 500 { return nil }
    vals.sort()
    return Double(vals[vals.count / 2])
}
