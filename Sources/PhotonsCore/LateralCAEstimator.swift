import Foundation

/// 637 — automatic lateral-CA measurement (docs/tasks/029-ca-correction.md §4.4 / §5.5 step 2).
///
/// `red` / `blue` are α_R / α_B in the same sign and unit as `OpticsGroup.caRed` / `caBlue`:
/// **positive means that channel's image is larger than green's** (the channel buffer at output
/// pixel `p` holds scene content from `c + (p - c) / (1 + α)`; the renderer corrects it by sampling
/// at `c + (p - c) · (1 + α)`). `nil` means that channel has no measurable CA (score ≤ 0.5 or
/// |α| < 1e-4) — we never write a fake `0` for "not measurable".
public struct LateralCAEstimate: Sendable, Equatable {
    public let red: Double?
    public let blue: Double?
    public let scoreRed: Double
    public let scoreBlue: Double
    public let samples: Int

    public init(red: Double?, blue: Double?, scoreRed: Double, scoreBlue: Double, samples: Int) {
        self.red = red
        self.blue = blue
        self.scoreRed = scoreRed
        self.scoreBlue = scoreBlue
        self.samples = samples
    }
}

public enum LateralCAEstimator {

    /// Lower bound on usable radial edge samples. Fewer than this anywhere and the estimate is
    /// `nil` rather than a guess from a handful of edges.
    private static let minimumSamples = 200
    /// Strongest radial edge points used for scoring (029 §4.4 caps this at 40,000).
    private static let maximumSamples = 40_000
    /// Search range and steps from 029 §4.4.
    private static let searchLimit = 0.005
    private static let coarseStep = 5e-4
    private static let fineStep = 1e-4
    /// Acceptance gates.
    private static let minimumScore = 0.5
    private static let minimumAlpha = 1e-4
    /// Half-width of the radial edge profile (samples at k·stride, k ∈ -2…2).
    private static let profileHalf = 2

    private struct Candidate {
        var ox: Double        // x - cx
        var oy: Double        // y - cy
        var sx: Double        // radial unit x · stride
        var sy: Double        // radial unit y · stride
        var strength: Double  // normalized |∇G|, used for top-40k selection
    }

    private struct SamplePoint {
        var ox: Double
        var oy: Double
        var sx: Double
        var sy: Double
        // Unit-normalized (zero-mean) green radial profile at offsets -2…2 · stride.
        var g0: Double
        var g1: Double
        var g2: Double
        var g3: Double
        var g4: Double
    }

    /// Estimate R/B radial magnification relative to G from a decoded scene-linear, upright buffer.
    ///
    /// Works directly on `image.rgba` (no `CIRAWFilter`, no CIImage). The buffer is decimated by an
    /// integer stride so the long edge is ≈2000 px without copying the full image; 60 MP
    /// (9504×6336) uses stride 5 → 1901×1268 and stays a sub-second sweep (roughly
    /// samples × 5 profile points × 42 α candidates per channel).
    public static func estimate(from image: LinearImage,
                                lensProfile: LensProfile? = nil) -> LateralCAEstimate? {
        // Contract: the input is already upright. A non-upright buffer is refused rather than
        // measured in the wrong geometry.
        guard image.isUpright, image.width >= 16, image.height >= 16 else { return nil }
        let w = image.width, h = image.height
        let stride = max(1, Int(ceil(Double(max(w, h)) / 2000.0)))
        let gridW = (w - 1) / stride + 1
        let gridH = (h - 1) / stride + 1
        guard gridW >= 3, gridH >= 3 else { return nil }

        let cx = Double(w - 1) * 0.5
        let cy = Double(h - 1) * 0.5
        let halfDiagonal = (cx * cx + cy * cy).squareRoot()
        guard halfDiagonal > 0 else { return nil }

        // 786 — a per-plane profile (requiresOwnWarp) is applied per channel in S0, so the buffer
        // here is pre-warp. Measure residual CA in the *warped* coordinate system, exactly as S0
        // samples it. Profiles without per-plane data leave the 637 path bit-identical.
        let warpProfile: LensProfile? = lensProfile.flatMap {
            $0.requiresOwnWarp && $0.planes.count >= 3 ? $0 : nil
        }

        // Decimated green grid only (≤ ~2.6 M floats, never a copy of the full image).
        var green = [Float](repeating: 0, count: gridW * gridH)
        image.rgba.withUnsafeBufferPointer { buf in
            if let profile = warpProfile {
                for j in 0..<gridH {
                    let y = Double(j * stride)
                    for i in 0..<gridW {
                        let x = Double(i * stride)
                        let (wx, wy) = warpedCoordinate(x: x, y: y, channel: 1,
                                                        width: w, height: h, profile: profile)
                        green[j * gridW + i] = Float(bilinear(buf, width: w, height: h,
                                                              x: wx, y: wy, channel: 1))
                    }
                }
            } else {
                for j in 0..<gridH {
                    let y = j * stride
                    for i in 0..<gridW {
                        let x = i * stride
                        green[j * gridW + i] = Float(buf[(y * w + x) * 4 + 1])
                    }
                }
            }
        }

        let maxRadius = 0.35 * halfDiagonal
        // Keep profiles and ±0.5 % resampling inside the frame.
        let margin = Double(3 * stride) + 0.007 * halfDiagonal + 2.0
        var heap: [Candidate] = []
        heap.reserveCapacity(maximumSamples)

        func stronger(_ a: Candidate, _ b: Candidate) -> Bool { a.strength >= b.strength }

        func siftUp(_ start: Int) {
            var i = start
            while i > 0 {
                let p = (i - 1) / 2
                if stronger(heap[i], heap[p]) { break } // min-heap at root
                heap.swapAt(i, p)
                i = p
            }
        }

        func siftDown(_ start: Int) {
            var i = start
            let n = heap.count
            while true {
                let l = 2 * i + 1, r = l + 1
                var smallest = i
                if l < n, !stronger(heap[l], heap[smallest]) { smallest = l }
                if r < n, !stronger(heap[r], heap[smallest]) { smallest = r }
                if smallest == i { break }
                heap.swapAt(i, smallest)
                i = smallest
            }
        }

        func push(_ c: Candidate) {
            if heap.count < maximumSamples {
                heap.append(c)
                siftUp(heap.count - 1)
            } else if c.strength > heap[0].strength {
                heap[0] = c
                siftDown(0)
            }
        }

        for j in 1..<(gridH - 1) {
            let y = Double(j * stride)
            if y < margin || y > Double(h - 1) - margin { continue }
            for i in 1..<(gridW - 1) {
                let x = Double(i * stride)
                if x < margin || x > Double(w - 1) - margin { continue }
                let gC = Double(green[j * gridW + i])
                let gx = (Double(green[j * gridW + i + 1]) - Double(green[j * gridW + i - 1]))
                    / Double(2 * stride)
                let gy = (Double(green[(j + 1) * gridW + i]) - Double(green[(j - 1) * gridW + i]))
                    / Double(2 * stride)
                let mag = (gx * gx + gy * gy).squareRoot()
                guard mag.isFinite, mag > 0 else { continue }
                // Relative gradient, normalized by max(|G|, 1e-3) so dark linear samples cannot
                // divide by ~0; threshold 0.05 is on this normalized quantity.
                let normMag = mag / max(abs(gC), 1e-3)
                guard normMag.isFinite, normMag > 0.05 else { continue }
                let dx = x - cx, dy = y - cy
                let radius = (dx * dx + dy * dy).squareRoot()
                guard radius > maxRadius else { continue }
                let rx = dx / radius, ry = dy / radius
                // Radial edges have a gradient parallel to the radius. Sign is irrelevant (a bright
                // inside / dark outside edge and its reverse both correlate their own profiles), so
                // take |cos| > 0.8.
                let cosAngle = (gx * rx + gy * ry) / mag
                guard abs(cosAngle) > 0.8 else { continue }
                push(Candidate(ox: dx, oy: dy, sx: rx * Double(stride),
                               sy: ry * Double(stride), strength: normMag))
            }
        }
        guard heap.count >= minimumSamples else { return nil }
        heap.sort { $0.strength > $1.strength }

        let rgba = image.rgba

        @inline(__always)
        func sampleBilinear(_ buf: UnsafeBufferPointer<Float16>, _ px: Double, _ py: Double,
                            _ channel: Int) -> Double {
            let x = min(max(px, 0), Double(w - 1))
            let y = min(max(py, 0), Double(h - 1))
            let x0 = Int(x), y0 = Int(y)
            let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
            let fx = x - Double(x0), fy = y - Double(y0)
            let o00 = (y0 * w + x0) * 4 + channel
            let o10 = (y0 * w + x1) * 4 + channel
            let o01 = (y1 * w + x0) * 4 + channel
            let o11 = (y1 * w + x1) * 4 + channel
            let top = Double(buf[o00]) * (1 - fx) + Double(buf[o10]) * fx
            let bottom = Double(buf[o01]) * (1 - fx) + Double(buf[o11]) * fx
            return top * (1 - fy) + bottom * fy
        }

        // Build the green reference profile for each selected edge point. Profiles are mean-
        // subtracted and unit-normalized so score(α) = mean_i dot(gHat_i, cHat_i(α)) ∈ [-1, 1]
        // is a Pearson correlation averaged over edge points.
        var samples: [SamplePoint] = []
        samples.reserveCapacity(heap.count)
        let result: LateralCAEstimate? = rgba.withUnsafeBufferPointer { buf in
            // 786 — with a per-plane profile, map the sample coordinate through the channel's
            // S0 lens plane first (then bilinear sample); otherwise keep the 637 direct sampler.
            func channelSample(_ qx: Double, _ qy: Double, _ channel: Int) -> Double {
                if let profile = warpProfile {
                    let (wx, wy) = warpedCoordinate(x: qx, y: qy, channel: channel,
                                                    width: w, height: h, profile: profile)
                    return bilinear(buf, width: w, height: h, x: wx, y: wy, channel: channel)
                }
                return sampleBilinear(buf, qx, qy, channel)
            }

            for c in heap {
                let x = cx + c.ox, y = cy + c.oy
                var p = [Double](repeating: 0, count: 5)
                var sum = 0.0
                for k in -profileHalf...profileHalf {
                    let t = Double(k)
                    let qx = x + t * c.sx, qy = y + t * c.sy
                    let v = channelSample(qx, qy, 1)
                    p[k + profileHalf] = v
                    sum += v
                }
                let mean = sum / 5.0
                var norm2 = 0.0
                for k in 0..<5 { p[k] -= mean; norm2 += p[k] * p[k] }
                let norm = norm2.squareRoot()
                guard norm.isFinite, norm > 1e-9 else { continue }
                samples.append(SamplePoint(ox: c.ox, oy: c.oy, sx: c.sx, sy: c.sy,
                                           g0: p[0] / norm, g1: p[1] / norm,
                                           g2: p[2] / norm, g3: p[3] / norm, g4: p[4] / norm))
            }

            guard samples.count >= minimumSamples else { return nil }
            let n = samples.count

            func score(channel: Int, alpha: Double) -> Double {
                let scale = 1.0 + alpha
                var total = 0.0
                for sp in samples {
                    let bx = sp.ox * scale, by = sp.oy * scale
                    let ux = sp.sx * scale, uy = sp.sy * scale
                    var c0 = 0.0, c1 = 0.0, c2 = 0.0, c3 = 0.0, c4 = 0.0
                    c0 = channelSample(cx + bx - 2 * ux, cy + by - 2 * uy, channel)
                    c1 = channelSample(cx + bx - ux, cy + by - uy, channel)
                    c2 = channelSample(cx + bx, cy + by, channel)
                    c3 = channelSample(cx + bx + ux, cy + by + uy, channel)
                    c4 = channelSample(cx + bx + 2 * ux, cy + by + 2 * uy, channel)
                    let mean = (c0 + c1 + c2 + c3 + c4) * 0.2
                    let d0 = c0 - mean, d1 = c1 - mean, d2 = c2 - mean, d3 = c3 - mean, d4 = c4 - mean
                    let norm = (d0 * d0 + d1 * d1 + d2 * d2 + d3 * d3 + d4 * d4).squareRoot()
                    if norm > 1e-12 {
                        total += (sp.g0 * d0 + sp.g1 * d1 + sp.g2 * d2 + sp.g3 * d3 + sp.g4 * d4) / norm
                    }
                }
                return min(1.0, max(-1.0, total / Double(n)))
            }

            func search(channel: Int) -> (alpha: Double, score: Double) {
                var bestAlpha = 0.0
                var bestScore = -Double.infinity
                // Coarse sweep: -0.005 … +0.005 in 5e-4 steps.
                let coarseCount = Int((2 * searchLimit / coarseStep).rounded()) // 20
                for i in 0...coarseCount {
                    let a = -searchLimit + Double(i) * coarseStep
                    let s = score(channel: channel, alpha: a)
                    if s > bestScore { bestScore = s; bestAlpha = a }
                }
                // Fine sweep: ±0.001 around the coarse peak in 1e-4 steps, clamped to the range.
                let fineCount = Int((2 * coarseStep / fineStep).rounded()) // 10
                var fineAlphas: [Double] = []
                var fineScores: [Double] = []
                var bestIndex = 0
                var fineBest = -Double.infinity
                for i in -fineCount...fineCount {
                    let a = min(searchLimit, max(-searchLimit, bestAlpha + Double(i) * fineStep))
                    let s = score(channel: channel, alpha: a)
                    fineAlphas.append(a)
                    fineScores.append(s)
                    if s > fineBest { fineBest = s; bestIndex = fineAlphas.count - 1 }
                }
                // Parabolic peak through best and its two neighbours → α precision ~1e-5.
                var peakAlpha = fineAlphas[bestIndex]
                if bestIndex > 0, bestIndex + 1 < fineAlphas.count {
                    let h = fineAlphas[bestIndex] - fineAlphas[bestIndex - 1]
                    let h2 = fineAlphas[bestIndex + 1] - fineAlphas[bestIndex]
                    if abs(h - h2) < 1e-12, h > 1e-7 {
                        let y0 = fineScores[bestIndex - 1]
                        let y1 = fineScores[bestIndex]
                        let y2 = fineScores[bestIndex + 1]
                        let denom = y0 - 2 * y1 + y2
                        if denom < -1e-12 {
                            let delta = max(-h, min(h, h * (y0 - y2) / (2 * denom)))
                            peakAlpha = min(searchLimit, max(-searchLimit, peakAlpha + delta))
                        }
                    }
                }
                let peakScore = score(channel: channel, alpha: peakAlpha)
                return (peakAlpha, peakScore)
            }

            let (redAlpha, redScore) = search(channel: 0)
            let (blueAlpha, blueScore) = search(channel: 2)

            func accept(_ alpha: Double, _ score: Double) -> Double? {
                guard score.isFinite, score > minimumScore, abs(alpha) >= minimumAlpha else { return nil }
                return alpha
            }
            return LateralCAEstimate(
                red: accept(redAlpha, redScore), blue: accept(blueAlpha, blueScore),
                scoreRed: redScore, scoreBlue: blueScore, samples: n)
        }
        return result
    }

    // MARK: - 786 per-plane lens warp sampling (mirror of `s0_geometry_lens`)

    /// Bilinear sample at clamping pixel coordinates, same clamp logic as the 637 local
    /// `sampleBilinear`. Kept static so the profile path can share it from the green grid loop.
    private static func bilinear(_ buf: UnsafeBufferPointer<Float16>,
                                 width w: Int, height h: Int,
                                 x px: Double, y py: Double, channel: Int) -> Double {
        let x = min(max(px, 0), Double(w - 1))
        let y = min(max(py, 0), Double(h - 1))
        let x0 = Int(x), y0 = Int(y)
        let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
        let fx = x - Double(x0), fy = y - Double(y0)
        let o00 = (y0 * w + x0) * 4 + channel
        let o10 = (y0 * w + x1) * 4 + channel
        let o01 = (y1 * w + x0) * 4 + channel
        let o11 = (y1 * w + x1) * 4 + channel
        let top = Double(buf[o00]) * (1 - fx) + Double(buf[o10]) * fx
        let bottom = Double(buf[o01]) * (1 - fx) + Double(buf[o11]) * fx
        return top * (1 - fy) + bottom * fy
    }

    /// Map estimator index coordinate `q` through the file's per-channel lens plane, matching
    /// `s0_geometry_lens` (`gid + 0.5`, centre in pixels, half-diagonal normalised radius, even
    /// powers via `LensWarpPlane.radialScale(at:)`, sample at `center + d * s_c`). The estimator's
    /// index coordinate corresponds to pixel centre `q + 0.5`, so the result is converted back to
    /// index coordinates. Only called when `warpProfile != nil`.
    private static func warpedCoordinate(x qx: Double, y qy: Double, channel: Int,
                                         width w: Int, height h: Int,
                                         profile: LensProfile) -> (Double, Double) {
        let px = qx + 0.5
        let py = qy + 0.5
        let lcX = profile.centerX * Double(w)
        let lcY = profile.centerY * Double(h)
        let dx = px - lcX
        let dy = py - lcY
        let r = hypot(dx, dy) / (0.5 * hypot(Double(w), Double(h)))
        let plane = profile.planes[channel == 0 ? 0 : (channel == 1 ? 1 : 2)]
        let s = plane.radialScale(at: r)
        return (lcX + dx * s - 0.5, lcY + dy * s - 0.5)
    }
}
