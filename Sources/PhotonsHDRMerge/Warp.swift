import Foundation
import Swift

// Lanczos-3 resampling of a frame into the reference geometry:
// out(p) = frame(H(p)), clamped to the min/max of the 4×4 neighbourhood (anti-ringing).
// Continuous coordinates with pixel centres at +0.5; valid where H(p) falls inside the frame.

@inline(__always)
func hdrLanczos3(_ x: Double) -> Double {
    if x == 0 { return 1.0 }
    let ax = abs(x)
    if ax >= 3.0 { return 0.0 }
    let px = Double.pi * x
    let sinc = sin(px) / px
    let px3 = px / 3.0
    let sinc3 = sin(px3) / px3
    return sinc * sinc3
}

private let hdrLanczosTableSize = 16384

/// Precomputed normalised 6-tap Lanczos-3 weights indexed by the fractional coordinate in [0,1).
/// Sampling weights depend only on `frac(ux)`, so the table removes 24 `sin` calls per pixel.
private let hdrLanczosWeights: [Double] = {
    var table = [Double](repeating: 0, count: hdrLanczosTableSize * 6)
    for i in 0..<hdrLanczosTableSize {
        let frac = Double(i) / Double(hdrLanczosTableSize)
        var w = [Double](repeating: 0, count: 6)
        var sum = 0.0
        for k in 0..<6 {
            let v = hdrLanczos3(frac + Double(2 - k))
            w[k] = v
            sum += v
        }
        if sum != 0 { for k in 0..<6 { w[k] /= sum } }
        for k in 0..<6 { table[i * 6 + k] = w[k] }
    }
    return table
}()

private let hdrLanczosWeightsPtr: UnsafePointer<Double> =
    hdrLanczosWeights.withUnsafeBufferPointer { $0.baseAddress! }

@inline(__always)
private func hdrSampleLanczos3Ptr(_ r: UnsafePointer<Float>,
                                  _ g: UnsafePointer<Float>,
                                  _ b: UnsafePointer<Float>,
                                  _ w: Int, _ h: Int,
                                  _ sx: Double, _ sy: Double) -> (Float, Float, Float) {
    // Pixel centres at +0.5; convert to pixel-index coordinates.
    let ux = sx - 0.5
    let uy = sy - 0.5
    let ix0 = Int(floor(ux))
    let iy0 = Int(floor(uy))
    let fx = ux - Double(ix0)
    let fy = uy - Double(iy0)
    let txi = min(hdrLanczosTableSize - 1, max(0, Int(fx * Double(hdrLanczosTableSize))))
    let tyi = min(hdrLanczosTableSize - 1, max(0, Int(fy * Double(hdrLanczosTableSize))))
    let tab = hdrLanczosWeightsPtr
    let wxBase = txi * 6
    let wyBase = tyi * 6

    let x0 = hdrClampInt(ix0 - 2, 0, w - 1)
    let x1 = hdrClampInt(ix0 - 1, 0, w - 1)
    let x2 = hdrClampInt(ix0, 0, w - 1)
    let x3 = hdrClampInt(ix0 + 1, 0, w - 1)
    let x4 = hdrClampInt(ix0 + 2, 0, w - 1)
    let x5 = hdrClampInt(ix0 + 3, 0, w - 1)
    let y0 = hdrClampInt(iy0 - 2, 0, h - 1) * w
    let y1 = hdrClampInt(iy0 - 1, 0, h - 1) * w
    let y2 = hdrClampInt(iy0, 0, h - 1) * w
    let y3 = hdrClampInt(iy0 + 1, 0, h - 1) * w
    let y4 = hdrClampInt(iy0 + 2, 0, h - 1) * w
    let y5 = hdrClampInt(iy0 + 3, 0, h - 1) * w
    let wx0 = tab[wxBase], wx1 = tab[wxBase + 1], wx2 = tab[wxBase + 2]
    let wx3 = tab[wxBase + 3], wx4 = tab[wxBase + 4], wx5 = tab[wxBase + 5]
    let wy0 = tab[wyBase], wy1 = tab[wyBase + 1], wy2 = tab[wyBase + 2]
    let wy3 = tab[wyBase + 3], wy4 = tab[wyBase + 4], wy5 = tab[wyBase + 5]

    var sr = 0.0, sg = 0.0, sb = 0.0
    // Row 0..5, tap 0..5 in the same order as the original loop (ky outer, kx inner).
    func addRow(_ row: Int, _ wy: Double) {
        let t0 = wy * wx0, t1 = wy * wx1, t2 = wy * wx2
        let t3 = wy * wx3, t4 = wy * wx4, t5 = wy * wx5
        let i0 = row + x0, i1 = row + x1, i2 = row + x2
        let i3 = row + x3, i4 = row + x4, i5 = row + x5
        sr += Double(r[i0]) * t0; sr += Double(r[i1]) * t1; sr += Double(r[i2]) * t2
        sr += Double(r[i3]) * t3; sr += Double(r[i4]) * t4; sr += Double(r[i5]) * t5
        sg += Double(g[i0]) * t0; sg += Double(g[i1]) * t1; sg += Double(g[i2]) * t2
        sg += Double(g[i3]) * t3; sg += Double(g[i4]) * t4; sg += Double(g[i5]) * t5
        sb += Double(b[i0]) * t0; sb += Double(b[i1]) * t1; sb += Double(b[i2]) * t2
        sb += Double(b[i3]) * t3; sb += Double(b[i4]) * t4; sb += Double(b[i5]) * t5
    }
    addRow(y0, wy0)
    addRow(y1, wy1)
    addRow(y2, wy2)
    addRow(y3, wy3)
    addRow(y4, wy4)
    addRow(y5, wy5)

    // Clamp to the range of the 4×4 neighbourhood around the sample.
    var minR = Float.infinity, maxR = -Float.infinity
    var minG = Float.infinity, maxG = -Float.infinity
    var minB = Float.infinity, maxB = -Float.infinity
    let bx = ix0 - 1
    let by = iy0 - 1
    for dy in 0..<4 {
        let yy = hdrClampInt(by + dy, 0, h - 1)
        let row = yy * w
        for dx in 0..<4 {
            let xx = hdrClampInt(bx + dx, 0, w - 1)
            let p = row + xx
            let rv = r[p], gv = g[p], bv = b[p]
            if rv < minR { minR = rv }; if rv > maxR { maxR = rv }
            if gv < minG { minG = gv }; if gv > maxG { maxG = gv }
            if bv < minB { minB = bv }; if bv > maxB { maxB = bv }
        }
    }
    let fr = Float(sr)
    let fg = Float(sg)
    let fb = Float(sb)
    return (fr < minR ? minR : (fr > maxR ? maxR : fr),
            fg < minG ? minG : (fg > maxG ? maxG : fg),
            fb < minB ? minB : (fb > maxB ? maxB : fb))
}

func hdrSampleLanczos3(_ img: RGBImage, _ sx: Double, _ sy: Double) -> (Float, Float, Float) {
    return img.r.withUnsafeBufferPointer { r in
        img.g.withUnsafeBufferPointer { g in
            img.b.withUnsafeBufferPointer { b in
                hdrSampleLanczos3Ptr(r.baseAddress!, g.baseAddress!, b.baseAddress!,
                                     img.w, img.h, sx, sy)
            }
        }
    }
}

/// Resample `img` into the reference geometry through `h`. Returns (image, valid).
func hdrWarpImage(_ img: RGBImage, h: [Double]) -> (RGBImage, [Bool]) {
    let w = img.w, hh = img.h
    var out = RGBImage(w: w, h: hh)
    var valid = [Bool](repeating: false, count: w * hh)
    if w == 0 || hh == 0 { return (out, valid) }
    let h0 = h[0], h1 = h[1], h2 = h[2]
    let h3 = h[3], h4 = h[4], h5 = h[5]
    let h6 = h[6], h7 = h[7], h8 = h[8]
    let dw = Double(w), dh = Double(hh)
    img.r.withUnsafeBufferPointer { rb in
        img.g.withUnsafeBufferPointer { gb in
            img.b.withUnsafeBufferPointer { bb in
                out.r.withUnsafeMutableBufferPointer { orb in
                    out.g.withUnsafeMutableBufferPointer { ogb in
                        out.b.withUnsafeMutableBufferPointer { obb in
                            valid.withUnsafeMutableBufferPointer { vb in
                                let r = rb.baseAddress!, g = gb.baseAddress!, b = bb.baseAddress!
                                let or = orb.baseAddress!, og = ogb.baseAddress!, ob = obb.baseAddress!
                                let vp = vb.baseAddress!
                                for y in 0..<hh {
                                    let py = Double(y) + 0.5
                                    let row = y * w
                                    for x in 0..<w {
                                        let px = Double(x) + 0.5
                                        let den = h6 * px + h7 * py + h8
                                        let qx = (h0 * px + h1 * py + h2) / den
                                        let qy = (h3 * px + h4 * py + h5) / den
                                        if qx.isFinite && qy.isFinite && qx >= 0.0 && qy >= 0.0
                                            && qx <= dw && qy <= dh {
                                            let (rv, gv, bv) = hdrSampleLanczos3Ptr(
                                                r, g, b, w, hh, qx, qy)
                                            let p = row + x
                                            or[p] = rv
                                            og[p] = gv
                                            ob[p] = bv
                                            vp[p] = true
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    return (out, valid)
}
