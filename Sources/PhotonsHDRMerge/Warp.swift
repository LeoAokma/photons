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

func hdrSampleLanczos3(_ img: RGBImage, _ sx: Double, _ sy: Double) -> (Float, Float, Float) {
    let w = img.w, h = img.h
    // Pixel centres at +0.5; convert to pixel-index coordinates.
    let ux = sx - 0.5
    let uy = sy - 0.5
    let ix0 = Int(floor(ux))
    let iy0 = Int(floor(uy))
    var wx = [Double](repeating: 0, count: 6)
    var wy = [Double](repeating: 0, count: 6)
    var swx = 0.0, swy = 0.0
    for k in 0..<6 {
        let dx = ux - Double(ix0 - 2 + k)
        let dy = uy - Double(iy0 - 2 + k)
        let ax = hdrLanczos3(dx)
        let ay = hdrLanczos3(dy)
        wx[k] = ax
        wy[k] = ay
        swx += ax
        swy += ay
    }
    if swx != 0 { for k in 0..<6 { wx[k] /= swx } }
    if swy != 0 { for k in 0..<6 { wy[k] /= swy } }
    var sr = 0.0, sg = 0.0, sb = 0.0
    for ky in 0..<6 {
        let yy = hdrClampInt(iy0 - 2 + ky, 0, h - 1)
        let wyv = wy[ky]
        let row = yy * w
        for kx in 0..<6 {
            let xx = hdrClampInt(ix0 - 2 + kx, 0, w - 1)
            let wv = wyv * wx[kx]
            let p = row + xx
            sr += Double(img.r[p]) * wv
            sg += Double(img.g[p]) * wv
            sb += Double(img.b[p]) * wv
        }
    }
    // Clamp to the range of the 4×4 neighbourhood around the sample.
    let bx = Int(floor(ux)) - 1
    let by = Int(floor(uy)) - 1
    var minR = Float.infinity, maxR = -Float.infinity
    var minG = Float.infinity, maxG = -Float.infinity
    var minB = Float.infinity, maxB = -Float.infinity
    for dy in 0..<4 {
        let yy = hdrClampInt(by + dy, 0, h - 1)
        let row = yy * w
        for dx in 0..<4 {
            let xx = hdrClampInt(bx + dx, 0, w - 1)
            let p = row + xx
            let r = img.r[p], g = img.g[p], b = img.b[p]
            if r < minR { minR = r }; if r > maxR { maxR = r }
            if g < minG { minG = g }; if g > maxG { maxG = g }
            if b < minB { minB = b }; if b > maxB { maxB = b }
        }
    }
    func clampVal(_ v: Double, _ lo: Float, _ hi: Float) -> Float {
        let f = Float(v)
        return f < lo ? lo : (f > hi ? hi : f)
    }
    return (clampVal(sr, minR, maxR), clampVal(sg, minG, maxG), clampVal(sb, minB, maxB))
}

/// Resample `img` into the reference geometry through `h`. Returns (image, valid).
func hdrWarpImage(_ img: RGBImage, h: [Double]) -> (RGBImage, [Bool]) {
    let w = img.w, hh = img.h
    var out = RGBImage(w: w, h: hh)
    var valid = [Bool](repeating: false, count: w * hh)
    if w == 0 || hh == 0 { return (out, valid) }
    for y in 0..<hh {
        let py = Double(y) + 0.5
        let row = y * w
        for x in 0..<w {
            let px = Double(x) + 0.5
            let q = hdrApplyH(h, px, py)
            if q.x.isFinite && q.y.isFinite && q.x >= 0.0 && q.y >= 0.0
                && q.x <= Double(w) && q.y <= Double(hh) {
                let (r, g, b) = hdrSampleLanczos3(img, q.x, q.y)
                let p = row + x
                out.r[p] = r
                out.g[p] = g
                out.b[p] = b
                valid[p] = true
            }
        }
    }
    return (out, valid)
}
