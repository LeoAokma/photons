import Foundation
import Swift

// Small shared math / image primitives. All deterministic, fixed order, no unordered reductions.

@inline(__always)
func hdrSmoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = min(max((x - a) / (b - a), 0.0), 1.0)
    return t * t * (3.0 - 2.0 * t)
}

@inline(__always)
func hdrMaxc(_ r: Float, _ g: Float, _ b: Float) -> Float {
    max(r, max(g, b))
}

@inline(__always)
func hdrLuma(_ r: Float, _ g: Float, _ b: Float) -> Float {
    0.25 * r + 0.6 * g + 0.15 * b
}

func hdrMedianSorted(_ v: inout [Float]) -> Float {
    if v.isEmpty { return 0 }
    v.sort()
    return v[v.count / 2]
}

@inline(__always)
func hdrClampInt(_ v: Int, _ lo: Int, _ hi: Int) -> Int {
    v < lo ? lo : (v > hi ? hi : v)
}

@inline(__always)
func hdrBilinearClamped(_ p: [Float], _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> Float {
    // Continuous coordinates with pixel centres at +0.5.
    let fx = x - 0.5
    let fy = y - 0.5
    let x0 = Int(floor(fx))
    let y0 = Int(floor(fy))
    let tx = fx - Float(x0)
    let ty = fy - Float(y0)
    let xa = hdrClampInt(x0, 0, w - 1)
    let xb = hdrClampInt(x0 + 1, 0, w - 1)
    let ya = hdrClampInt(y0, 0, h - 1)
    let yb = hdrClampInt(y0 + 1, 0, h - 1)
    let a = p[ya * w + xa]
    let b = p[ya * w + xb]
    let c = p[yb * w + xa]
    let d = p[yb * w + xb]
    let top = a + (b - a) * tx
    let bot = c + (d - c) * tx
    return top + (bot - top) * ty
}

/// Planar scalar image (row-major top-down).
struct Plane {
    var w: Int
    var h: Int
    var data: [Float]

    init(w: Int, h: Int, data: [Float]? = nil) {
        self.w = w
        self.h = h
        self.data = data ?? [Float](repeating: 0, count: max(0, w * h))
    }
}

/// Planar RGB image: separate R/G/B channel arrays, each w*h.
struct RGBImage {
    var w: Int
    var h: Int
    var r: [Float]
    var g: [Float]
    var b: [Float]

    init(w: Int, h: Int) {
        self.w = w
        self.h = h
        self.r = [Float](repeating: 0, count: max(0, w * h))
        self.g = [Float](repeating: 0, count: max(0, w * h))
        self.b = [Float](repeating: 0, count: max(0, w * h))
    }

    init(w: Int, h: Int, r: [Float], g: [Float], b: [Float]) {
        self.w = w
        self.h = h
        self.r = r
        self.g = g
        self.b = b
    }

    init(width: Int, height: Int, flat: [Float]) {
        self.w = width
        self.h = height
        let n = width * height
        var rr = [Float](repeating: 0, count: n)
        var gg = [Float](repeating: 0, count: n)
        var bb = [Float](repeating: 0, count: n)
        for i in 0..<n {
            rr[i] = flat[i * 3]
            gg[i] = flat[i * 3 + 1]
            bb[i] = flat[i * 3 + 2]
        }
        self.r = rr
        self.g = gg
        self.b = bb
    }
}

func hdrGaussianBlur(_ img: Plane, sigma: Float) -> Plane {
    if img.w == 0 || img.h == 0 { return Plane(w: img.w, h: img.h) }
    let s = Double(sigma)
    if s <= 0 { return img }
    let radius = max(1, Int(ceil(3.0 * s)))
    var k = [Double](repeating: 0, count: 2 * radius + 1)
    var sum = 0.0
    let denom = 2.0 * s * s
    for i in -radius...radius {
        let v = exp(-Double(i * i) / denom)
        k[i + radius] = v
        sum += v
    }
    for i in 0..<k.count { k[i] /= sum }
    let w = img.w, h = img.h
    // horizontal
    var tmp = [Float](repeating: 0, count: w * h)
    img.data.withUnsafeBufferPointer { srcBuf in
        k.withUnsafeBufferPointer { kBuf in
            tmp.withUnsafeMutableBufferPointer { tmpBuf in
                let src = srcBuf.baseAddress!
                let kb = kBuf.baseAddress!
                let dst = tmpBuf.baseAddress!
                for y in 0..<h {
                    let row = y * w
                    for x in 0..<w {
                        var acc = 0.0
                        if x >= radius && x < w - radius {
                            let base = row + x
                            var t = -radius
                            while t <= radius {
                                acc += Double(src[base + t]) * kb[t + radius]
                                t += 1
                            }
                        } else {
                            var t = -radius
                            while t <= radius {
                                let xx = x + t
                                let cx = xx < 0 ? 0 : (xx > w - 1 ? w - 1 : xx)
                                acc += Double(src[row + cx]) * kb[t + radius]
                                t += 1
                            }
                        }
                        dst[row + x] = Float(acc)
                    }
                }
            }
        }
    }
    // vertical
    var out = [Float](repeating: 0, count: w * h)
    tmp.withUnsafeBufferPointer { tmpBuf in
        k.withUnsafeBufferPointer { kBuf in
            out.withUnsafeMutableBufferPointer { outBuf in
                let src = tmpBuf.baseAddress!
                let kb = kBuf.baseAddress!
                let dst = outBuf.baseAddress!
                for y in 0..<h {
                    for x in 0..<w {
                        var acc = 0.0
                        if y >= radius && y < h - radius {
                            var t = -radius
                            while t <= radius {
                                acc += Double(src[(y + t) * w + x]) * kb[t + radius]
                                t += 1
                            }
                        } else {
                            var t = -radius
                            while t <= radius {
                                let yy = y + t
                                let cy = yy < 0 ? 0 : (yy > h - 1 ? h - 1 : yy)
                                acc += Double(src[cy * w + x]) * kb[t + radius]
                                t += 1
                            }
                        }
                        dst[y * w + x] = Float(acc)
                    }
                }
            }
        }
    }
    return Plane(w: w, h: h, data: out)
}

/// 2×2 box downsample, floor dimensions (at least 1).
func hdrHalfPlane(_ img: Plane) -> Plane {
    let w = img.w / 2
    let h = img.h / 2
    if w == 0 || h == 0 { return Plane(w: 0, h: 0, data: []) }
    var out = [Float](repeating: 0, count: w * h)
    for y in 0..<h {
        for x in 0..<w {
            let i0 = (2 * y) * img.w + (2 * x)
            let i1 = i0 + 1
            let i2 = i0 + img.w
            let i3 = i2 + 1
            out[y * w + x] = 0.25 * (img.data[i0] + img.data[i1] + img.data[i2] + img.data[i3])
        }
    }
    return Plane(w: w, h: h, data: out)
}

/// Box downsample an RGB image to fit within `maxEdge` on both sides, preserving aspect ratio.
func hdrFitBoxRGB(_ img: RGBImage, maxEdge: Int) -> RGBImage {
    let maxDim = max(img.w, img.h)
    if maxDim <= maxEdge || maxEdge <= 0 { return img }
    let scale = Double(maxEdge) / Double(maxDim)
    let nw = max(1, min(maxEdge, Int((Double(img.w) * scale).rounded())))
    let nh = max(1, min(maxEdge, Int((Double(img.h) * scale).rounded())))
    // Box filter over the corresponding source footprint (area average).
    var out = RGBImage(w: nw, h: nh)
    let sx = Double(img.w) / Double(nw)
    let sy = Double(img.h) / Double(nh)
    for y in 0..<nh {
        let y0 = Int(floor(Double(y) * sy))
        let y1 = min(img.h, max(y0 + 1, Int(ceil(Double(y + 1) * sy))))
        for x in 0..<nw {
            let x0 = Int(floor(Double(x) * sx))
            let x1 = min(img.w, max(x0 + 1, Int(ceil(Double(x + 1) * sx))))
            var sr = 0.0, sg = 0.0, sb = 0.0
            var n = 0
            for yy in y0..<y1 {
                for xx in x0..<x1 {
                    let i = yy * img.w + xx
                    sr += Double(img.r[i])
                    sg += Double(img.g[i])
                    sb += Double(img.b[i])
                    n += 1
                }
            }
            let inv = 1.0 / Double(max(1, n))
            let o = y * nw + x
            out.r[o] = Float(sr * inv)
            out.g[o] = Float(sg * inv)
            out.b[o] = Float(sb * inv)
        }
    }
    return out
}

/// 3×3 max neighbourhood of the max channel (demosaic saturation halo guard).
func hdrSaturationMap(_ img: RGBImage) -> [Float] {
    let w = img.w, h = img.h
    let n = w * h
    var m = [Float](repeating: 0, count: n)
    if w == 0 || h == 0 { return m }
    img.r.withUnsafeBufferPointer { rBuf in
        img.g.withUnsafeBufferPointer { gBuf in
            img.b.withUnsafeBufferPointer { bBuf in
                m.withUnsafeMutableBufferPointer { mBuf in
                    let r = rBuf.baseAddress!, g = gBuf.baseAddress!, b = bBuf.baseAddress!
                    let dst = mBuf.baseAddress!
                    for p in 0..<n {
                        let a = r[p], bb = g[p], c = b[p]
                        let ab = a > bb ? a : bb
                        dst[p] = ab > c ? ab : c
                    }
                }
            }
        }
    }
    var rows = [Float](repeating: 0, count: n)
    m.withUnsafeBufferPointer { mBuf in
        rows.withUnsafeMutableBufferPointer { rowsBuf in
            let src = mBuf.baseAddress!
            let dst = rowsBuf.baseAddress!
            for y in 0..<h {
                let row = y * w
                for x in 0..<w {
                    let xa = max(0, x - 1)
                    let xb = min(w - 1, x + 1)
                    var v = src[row + xa]
                    var xx = xa + 1
                    while xx <= xb {
                        let q = src[row + xx]
                        if q > v { v = q }
                        xx += 1
                    }
                    dst[row + x] = v
                }
            }
        }
    }
    var out = [Float](repeating: 0, count: n)
    rows.withUnsafeBufferPointer { rowsBuf in
        out.withUnsafeMutableBufferPointer { outBuf in
            let src = rowsBuf.baseAddress!
            let dst = outBuf.baseAddress!
            for y in 0..<h {
                let ya = max(0, y - 1)
                let yb = min(h - 1, y + 1)
                let row = y * w
                for x in 0..<w {
                    var v = src[ya * w + x]
                    var yy = ya + 1
                    while yy <= yb {
                        let q = src[yy * w + x]
                        if q > v { v = q }
                        yy += 1
                    }
                    dst[row + x] = v
                }
            }
        }
    }
    return out
}

// MARK: - Deterministic PRNG (xorshift64*, matching the reference's fixed-seed sampler)

struct HDRRng {
    var state: UInt64
    init(seed: UInt64) { state = max(seed, 1) }
    mutating func nextU64() -> UInt64 {
        var x = state
        x ^= x >> 12
        x ^= x << 25
        x ^= x >> 27
        state = x
        return x &* 0x2545_F491_4F6C_DD1D
    }
    mutating func below(_ n: Int) -> Int {
        Int(nextU64() % UInt64(max(1, n)))
    }
    mutating func unit() -> Double {
        Double(nextU64() >> 11) / Double(UInt64(1) << 53)
    }
}

// MARK: - 3×3 / 9×9 linear algebra and symmetric eigen (cyclic Jacobi)

func hdrMul3(_ a: [Double], _ b: [Double]) -> [Double] {
    var r = [Double](repeating: 0, count: 9)
    for i in 0..<3 {
        for j in 0..<3 {
            var s = 0.0
            for k in 0..<3 { s += a[i * 3 + k] * b[k * 3 + j] }
            r[i * 3 + j] = s
        }
    }
    return r
}

@inline(__always)
func hdrApplyH(_ h: [Double], _ x: Double, _ y: Double) -> (x: Double, y: Double) {
    let w = h[6] * x + h[7] * y + h[8]
    let ux = h[0] * x + h[1] * y + h[2]
    let uy = h[3] * x + h[4] * y + h[5]
    return (ux / w, uy / w)
}

/// Solve `a · x = b` (n×n row-major) by Gaussian elimination with partial pivoting.
func hdrSolve(_ aIn: [Double], _ bIn: [Double], _ n: Int) -> [Double]? {
    var a = aIn
    var b = bIn
    for col in 0..<n {
        var piv = col
        var best = abs(a[col * n + col])
        for i in (col + 1)..<n {
            let v = abs(a[i * n + col])
            if v > best { best = v; piv = i }
        }
        let pv = a[piv * n + col]
        if !(abs(pv) > 1e-300) || !pv.isFinite { return nil }
        if piv != col {
            for k in 0..<n { a.swapAt(piv * n + k, col * n + k) }
            b.swapAt(piv, col)
        }
        for r in (col + 1)..<n {
            let f = a[r * n + col] / a[col * n + col]
            if f != 0 {
                for k in col..<n { a[r * n + k] -= f * a[col * n + k] }
                b[r] -= f * b[col]
            }
        }
    }
    var x = [Double](repeating: 0, count: n)
    for r in stride(from: n - 1, through: 0, by: -1) {
        var s = 0.0
        for k in (r + 1)..<n { s += a[r * n + k] * x[k] }
        x[r] = (b[r] - s) / a[r * n + r]
    }
    return x.allSatisfy { $0.isFinite } ? x : nil
}

/// Eigen-decomposition of symmetric n×n (cyclic Jacobi): eigenvalues ascending + unit eigenvectors.
func hdrSymEigen(_ aIn: [Double], _ n: Int) -> (vals: [Double], vecs: [[Double]]) {
    var m = aIn
    var v = [Double](repeating: 0, count: n * n)
    for i in 0..<n { v[i * n + i] = 1.0 }
    for _ in 0..<100 {
        var off = 0.0
        for i in 0..<n {
            for j in 0..<n where j != i {
                let q = m[i * n + j]
                off += q * q
            }
        }
        var scale = 0.0
        for i in 0..<n {
            let d = m[i * n + i]
            scale += d * d
        }
        if scale < 1e-300 { scale = 1e-300 }
        if off <= 1e-24 * scale { break }
        for p in 0..<n {
            for q in (p + 1)..<n {
                let apq = m[p * n + q]
                if abs(apq) < 1e-300 { continue }
                let theta = (m[q * n + q] - m[p * n + p]) / (2.0 * apq)
                var t: Double
                if theta == 0.0 {
                    t = 1.0
                } else {
                    let sgn = theta > 0 ? 1.0 : -1.0
                    t = sgn / (abs(theta) + (theta * theta + 1.0).squareRoot())
                }
                let c = 1.0 / (t * t + 1.0).squareRoot()
                let s = t * c
                for k in 0..<n {
                    let mkp = m[k * n + p]
                    let mkq = m[k * n + q]
                    m[k * n + p] = c * mkp - s * mkq
                    m[k * n + q] = s * mkp + c * mkq
                }
                for k in 0..<n {
                    let mpk = m[p * n + k]
                    let mqk = m[q * n + k]
                    m[p * n + k] = c * mpk - s * mqk
                    m[q * n + k] = s * mpk + c * mqk
                }
                for k in 0..<n {
                    let vkp = v[k * n + p]
                    let vkq = v[k * n + q]
                    v[k * n + p] = c * vkp - s * vkq
                    v[k * n + q] = s * vkp + c * vkq
                }
            }
        }
    }
    var idx = Array(0..<n)
    idx.sort { m[$0 * n + $0] < m[$1 * n + $1] }
    let vals = idx.map { m[$0 * n + $0] }
    let vecs = idx.map { i in (0..<n).map { k in v[k * n + i] } }
    return (vals, vecs)
}

// MARK: - Point / homography helpers

struct HDRPoint {
    var x: Double
    var y: Double
}

func hdrTransferError2(_ h: [Double], _ a: HDRPoint, _ b: HDRPoint) -> Double {
    let p = hdrApplyH(h, a.x, a.y)
    let dx = p.x - b.x
    let dy = p.y - b.y
    return dx * dx + dy * dy
}
