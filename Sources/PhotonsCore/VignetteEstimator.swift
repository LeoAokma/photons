import Foundation

/// 784 — automatic vignette-correction estimate (Core only).
///
/// `amount` / `midpoint` / `feather` are in the exact units and sign convention of
/// `EffectsGroup.vignetteAmount` / `vignetteMidpoint` / `vignetteFeather` and `s3_vignette.metal`:
/// positive `amount` brightens the corners (it *undoes* lens falloff), `midpoint` is the 50 % point
/// on the half-diagonal radius scale (the frame corner is always 1.0), and `feather` is the width
/// of the transition band in percent (the kernel clamps it to ≥ 2 %). `nil` means there is no
/// significant, fittable vignette — we never write a fake `0`.
public struct VignetteEstimate: Sendable, Equatable {
    /// 0…300, written to `effects.vignetteAmount` (positive = brighten the corners; 794 widened
    /// the travel past 100 to the kernel's 4× gain ceiling).
    public let amount: Double
    /// 0…100, written to `effects.vignetteMidpoint`.
    public let midpoint: Double
    /// 2…350, written to `effects.vignetteFeather` (the kernel clamps feather to 2…350 %; 794
    /// widened the travel past 100 %).
    public let feather: Double
    /// Gain of the fitted model at `d = 1` (the corner), computed from the unrounded optimum;
    /// diagnostic only.
    public let cornerGain: Double
    /// Radial RMS of the corrected log-luminance `logY + logG`, computed from the unrounded
    /// optimum over the valid radial bins; dimensionless.
    public let residual: Double
    /// Number of pixel samples that entered the valid radial bins.
    public let samples: Int

    public init(amount: Double, midpoint: Double, feather: Double,
                cornerGain: Double, residual: Double, samples: Int) {
        self.amount = amount
        self.midpoint = midpoint
        self.feather = feather
        self.cornerGain = cornerGain
        self.residual = residual
        self.samples = samples
    }
}

public enum VignetteEstimator {

    private static let binCount = 20
    private static let minimumBinSamples = 50
    private static let minimumValidBins = 8
    /// Acceptance gates (784 spec §8).
    private static let minimumAmount = 2.0
    private static let maximumResidual = 0.12
    /// Search grids (784 spec §6).
    private static let coarseStep = 0.02
    private static let fineHalfWidth = 0.02
    private static let fineStep = 0.002
    /// The kernel's floor on the transition half-width.
    private static let minimumHalfWidth = 0.002
    /// 786 — fallback gates: reject degenerate flat fits (`m ≈ 0` / `feather ≈ 2`) that a
    /// row-detrended residual field can otherwise produce.
    private static let fallbackMinimumMidpoint = 20.0
    private static let fallbackMinimumFeather = 20.0

    /// Estimate the radial vignette correction that would flatten the picture, from a decoded
    /// scene-linear, upright buffer. Pure and deterministic: the same `LinearImage` returns the
    /// bit-identical result (no clock, randomness, or thread count involved).
    ///
    /// 786 — the primary path medians `logY` per radial bin. On real pictures whose scene is
    /// dominated by horizontal bands (sky / water / foreground) those bands dominate the radial
    /// medians and the fit is rejected (`residual` too high). Only when the primary fit fails do we
    /// fall back to a per-row detrended field: subtract each row's least-squares line `a + b·u`
    /// (`u` = normalised horizontal coordinate) from every valid pixel, preserving even x-terms and
    /// the radial falloff signal, then bin those residuals radially and fit the same model with the
    /// broad-shape gates (`midpoint >= 20`, `feather >= 20`). The primary result is unchanged bit
    /// for bit because it is returned whenever it succeeds.
    public static func estimate(from image: LinearImage) -> VignetteEstimate? {
        // Same contract as 637: the buffer must already be upright, and tiny frames do not carry
        // enough radial structure to fit; refuse rather than guess geometry from a rotated buffer.
        guard image.isUpright, image.width >= 16, image.height >= 16 else { return nil }

        let w = image.width, h = image.height

        // Decimate so the long edge is ~512 samples: the radial median is robust to the finer
        // grid, and this keeps the full-image walk cheap even on a 60 MP buffer.
        let stride = max(1, Int(ceil(Double(max(w, h)) / 512.0)))
        let gridW = (w - 1) / stride + 1
        let minimumRowSamples = max(8, gridW / 10)

        // Bin geometry is the kernel's: pixel centres, half-diagonal normalised so the corner is 1.
        let cx = Double(w) / 2.0
        let cy = Double(h) / 2.0
        let norm = 0.5 * hypot(Double(w), Double(h))
        guard norm > 0 else { return nil }

        var bins = [[Double]](repeating: [], count: binCount)
        var rowBins = [[Double]](repeating: [], count: binCount)
        let rgba = image.rgba
        rgba.withUnsafeBufferPointer { buf in
            var y = 0
            while y < h {
                var rowValues: [(u: Double, d: Double, logY: Double)] = []
                rowValues.reserveCapacity(gridW)
                var x = 0
                while x < w {
                    let o = (y * w + x) * 4
                    let r = Double(buf[o])
                    let g = Double(buf[o + 1])
                    let b = Double(buf[o + 2])
                    // Valid pixel: finite, non-negative, and NOT clipped at the ceiling. Clipping
                    // destroys the multiplicative falloff (and turns the corners into a plateau),
                    // so those pixels would bias the fit toward "no vignette" or the wrong sign.
                    if r.isFinite, g.isFinite, b.isFinite,
                       r >= 0, g >= 0, b >= 0,
                       max(r, max(g, b)) < 1.0 {
                        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
                        // Pure black carries no multiplicative signal (`log` would be −∞).
                        if luminance.isFinite, luminance >= 1e-5 {
                            let dx = Double(x) + 0.5 - cx
                            let dy = Double(y) + 0.5 - cy
                            let d = hypot(dx, dy) / norm
                            if d <= 1.0 {
                                let logY = log(luminance)
                                let index = min(binCount - 1, Int(d * Double(binCount)))
                                bins[index].append(logY)
                                let u = (Double(x) + 0.5 - Double(w) / 2.0) / (Double(w) / 2.0)
                                rowValues.append((u, d, logY))
                            }
                        }
                    }
                    x += stride
                }
                // Per-row linear detrend: remove the row mean and horizontal gradient so broad
                // horizontal scene bands stop dominating the radial profile.
                if rowValues.count >= minimumRowSamples {
                    let n = Double(rowValues.count)
                    var sumU = 0.0, sumY = 0.0
                    for v in rowValues {
                        sumU += v.u
                        sumY += v.logY
                    }
                    let meanU = sumU / n
                    let meanY = sumY / n
                    var sxx = 0.0, sxy = 0.0
                    for v in rowValues {
                        let du = v.u - meanU
                        sxx += du * du
                        sxy += du * (v.logY - meanY)
                    }
                    let b = sxx <= 1e-12 ? 0.0 : sxy / sxx
                    let a = meanY - b * meanU
                    for v in rowValues {
                        let residual = v.logY - (a + b * v.u)
                        let index = min(binCount - 1, Int(v.d * Double(binCount)))
                        rowBins[index].append(residual)
                    }
                }
                y += stride
            }
        }

        if let estimate = fit(bins: bins, requireBroadShape: false) { return estimate }
        return fit(bins: rowBins, requireBroadShape: true)
    }

    /// 784 fit pipeline extracted verbatim (786): per-bin median → grid fit → gates → output.
    /// `requireBroadShape` adds the 786 fallback gates on top of the primary thresholds.
    private static func fit(bins: [[Double]], requireBroadShape: Bool) -> VignetteEstimate? {
        // Per-bin median log-luminance: a median resists scene content and outlier pixels, and
        // the bin rejects thin rings with too little support to be evidence.
        var logY: [Double] = []
        var dCenters: [Double] = []
        var counts: [Int] = []
        for i in 0..<binCount {
            let values = bins[i]
            guard values.count >= minimumBinSamples else { continue }
            let sorted = values.sorted()
            let n = sorted.count
            let median = (n & 1) == 1
                ? sorted[n / 2]
                : 0.5 * (sorted[n / 2 - 1] + sorted[n / 2])
            logY.append(median)
            // Model radius of the bin: its midpoint (the bin is 0.05 wide on the kernel's scale).
            dCenters.append((Double(i) + 0.5) / Double(binCount))
            counts.append(n)
        }

        // Need enough valid rings across the radius, and support on both ends: without inner and
        // outer bins the falloff profile is unconstrained.
        guard logY.count >= minimumValidBins,
              dCenters.contains(where: { $0 < 0.35 }),
              dCenters.contains(where: { $0 > 0.75 }) else { return nil }
        let binN = logY.count

        // Global mean centring ("flatten the whole radial profile"), not a centre-bin reference:
        // at small midpoints the model already has gain near the centre, so only the global
        // variance is the correct objective (784 spec §6).
        let meanLogY = logY.reduce(0, +) / Double(binN)
        let centeredY = logY.map { $0 - meanLogY }
        // c = 0 ⇒ logG = 0: the best achievable residual of the flat model.
        let flatVariance = centeredY.reduce(0) { $0 + $1 * $1 } / Double(binN)
        let flatResidual = flatVariance.squareRoot()
        // 794: a perfectly flat radial profile has nothing to fit. The old grid happened to keep
        // c = 0 via strict `<`, but the extended c range lets a large-c candidate whose logG is
        // constant across bins cancel to 0 by floating-point rounding; refuse up front instead.
        guard flatVariance > 1e-24 else { return nil }

        /// Cost = variance over valid bins of `logY + logG(c, m, f)`, using the kernel's exact
        /// gain formula (`logG = log(1 + c * smoothstep(m − hw, m + hw, d))`). 794: `t` is the
        /// smoothstep per bin, precomputed once per (m, f) so the c-loop only pays for `log1p`.
        @inline(__always)
        func variance(c: Double, t: [Double]) -> Double {
            var sumLogG = 0.0
            var sumSquaredDeviation = 0.0
            for i in 0..<binN {
                let logG = c == 0 ? 0.0 : log1p(c * t[i])
                let dev = centeredY[i] + logG
                sumLogG += logG
                sumSquaredDeviation += dev * dev
            }
            let meanLogG = sumLogG / Double(binN)
            // `centeredY` has mean 0, so the mean of `dev` is `meanLogG`.
            return max(0.0, sumSquaredDeviation / Double(binN) - meanLogG * meanLogG)
        }

        // Smoothstep stations per (m, f), in bin order.
        var tPerBin = [Double](repeating: 0.0, count: binN)
        @inline(__always)
        func fillT(m: Double, f: Double) {
            let hw = halfWidth(midpoint: m, feather: f)
            let lo = m - hw
            let hi = m + hw
            for i in 0..<binN {
                tPerBin[i] = smoothstep(lo, hi, dCenters[i])
            }
        }

        // 794 coarse stations: m 0…1 (51), f 0.02…1.00 at 0.02 (50) + 1.05…3.50 at 0.05 (50),
        // c 0…1.00 at 0.02 (51) + 1.05…3.00 at 0.05 (40). The old-range stations are first and
        // unchanged, so old-range results stay bit-identical.
        let mStations: [Double] = (0...50).map { Double($0) * coarseStep }
        var fStations: [Double] = (1...50).map { Double($0) * coarseStep }
        fStations += (21...70).map { Double($0) * 0.05 }
        var cStations: [Double] = (0...50).map { Double($0) * coarseStep }
        cStations += (21...60).map { Double($0) * 0.05 }
        var bestCost = Double.infinity
        var bestC = 0.0, bestM = 0.0, bestF = 0.02
        for m in mStations {
            for f in fStations {
                fillT(m: m, f: f)
                for c in cStations {
                    let cost = variance(c: c, t: tPerBin)
                    if cost < bestCost {
                        bestCost = cost
                        bestC = c
                        bestM = m
                        bestF = f
                    }
                }
            }
        }

        // Fine grid: ±0.02 around the coarse optimum at 0.002, clamped to the 794 ranges.
        let fineSteps = Int((fineHalfWidth / fineStep).rounded()) // 10
        for mi in -fineSteps...fineSteps {
            let m = min(1.0, max(0.0, bestM + Double(mi) * fineStep))
            for fi in -fineSteps...fineSteps {
                let f = min(3.5, max(0.02, bestF + Double(fi) * fineStep))
                fillT(m: m, f: f)
                for ci in -fineSteps...fineSteps {
                    let c = min(3.0, max(0.0, bestC + Double(ci) * fineStep))
                    let cost = variance(c: c, t: tPerBin)
                    if cost < bestCost {
                        bestCost = cost
                        bestC = c
                        bestM = m
                        bestF = f
                    }
                }
            }
        }

        // Diagnostics use the unrounded optimum; the output sliders are rounded to their units.
        let residual = bestCost.squareRoot()
        let hw = halfWidth(midpoint: bestM, feather: bestF)
        let cornerT = smoothstep(bestM - hw, bestM + hw, 1.0)
        let cornerGain = 1.0 + bestC * cornerT
        let amount = min(300.0, max(0.0, (bestC * 100.0).rounded()))
        let midpoint = min(100.0, max(0.0, (bestM * 100.0).rounded()))
        let feather = min(350.0, max(2.0, (bestF * 100.0).rounded()))

        // Reject rather than write a guess: less than 2 slider units of correction, a fit that
        // leaves more than ~12 % gain residual, or a fit no flatter than the uncorrected profile.
        // The 786 row-detrended fallback additionally refuses degenerate broad shapes.
        guard amount >= minimumAmount,
              residual <= maximumResidual,
              residual < flatResidual,
              !requireBroadShape || (midpoint >= fallbackMinimumMidpoint
                                     && feather >= fallbackMinimumFeather) else { return nil }

        return VignetteEstimate(amount: amount, midpoint: midpoint, feather: feather,
                                cornerGain: cornerGain, residual: residual,
                                samples: counts.reduce(0, +))
    }

    // MARK: - kernel-identical model

    /// `halfWidth = max(f * 0.5 * (1 − inner), 0.002)` — byte-for-byte the same expression as
    /// `s3_vignette.metal`'s `halfWidth`, including the 0.2 % floor.
    @inline(__always)
    private static func halfWidth(midpoint: Double, feather: Double) -> Double {
        max(feather * 0.5 * (1.0 - midpoint), minimumHalfWidth)
    }

    /// Hermite smoothstep clamped to [0, 1], matching the Metal `smoothstep(edge0, edge1, x)`.
    @inline(__always)
    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }
}
