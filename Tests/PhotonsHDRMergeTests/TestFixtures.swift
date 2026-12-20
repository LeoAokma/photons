import Foundation
import XCTest
@testable import PhotonsHDRMerge

// Shared synthetic fixtures for the HDR merge tests (no Core dependency, pure procedural scenes).

struct TestRng {
    var state: UInt64
    init(_ seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func nextU64() -> UInt64 {
        var x = state
        x ^= x >> 12
        x ^= x << 25
        x ^= x >> 27
        state = x
        return x &* 0x2545_7491_4F6C_DD1D
    }
    mutating func unit() -> Double {
        Double(nextU64() >> 11) / Double(UInt64(1) << 53)
    }
    mutating func gauss() -> Float {
        let u1 = max(unit(), 1e-12)
        let u2 = unit()
        return Float((-2.0 * log(u1)).squareRoot() * cos(2.0 * Double.pi * u2))
    }
}

/// Procedural scene: multi-scale pseudo-random texture (gradients + blocks + fine texture),
/// scene-linear RGB in roughly 0.02..2.0.
struct SynthScene {
    let seed: UInt64

    @inline(__always)
    static func hash(_ ix: Int, _ iy: Int, _ salt: UInt64) -> Double {
        var h = UInt64(bitPattern: Int64(ix)) &* 0x9E37_79B9_7F4A_7C15
        h ^= UInt64(bitPattern: Int64(iy)) &* 0xC2B2_AE3D_27D4_EB4F
        h ^= salt &* 0x1656_67B1_9E37_79F9
        h ^= h >> 33
        h &*= 0xFF51_AFD7_ED55_8CCD
        h ^= h >> 33
        h &*= 0xC4CE_B9FE_1A85_EC53
        h ^= h >> 33
        return Double(h >> 11) / Double(UInt64(1) << 53)
    }

    @inline(__always)
    func hashP(_ ix: Int, _ iy: Int, _ salt: UInt64) -> Double {
        SynthScene.hash(ix, iy, seed &+ salt)
    }

    func valueNoise(_ x: Double, _ y: Double, _ salt: UInt64) -> Double {
        let xf = floor(x), yf = floor(y)
        let tx = x - xf, ty = y - yf
        let ux = tx * tx * (3.0 - 2.0 * tx)
        let uy = ty * ty * (3.0 - 2.0 * ty)
        let ix = Int(xf), iy = Int(yf)
        let a = hashP(ix, iy, salt)
        let b = hashP(ix + 1, iy, salt)
        let c = hashP(ix, iy + 1, salt)
        let d = hashP(ix + 1, iy + 1, salt)
        let top = a + (b - a) * ux
        let bot = c + (d - c) * ux
        return (top + (bot - top) * uy) * 2.0 - 1.0
    }

    func rgb(_ x: Double, _ y: Double) -> (Float, Float, Float) {
        let phase = Double(seed % 997) * 0.013
        let s1 = sin(0.071 * x + 0.03 * y + 0.4 + phase) * cos(0.053 * y - 0.02 * x + 1.1 + phase * 0.7)
        let s2 = sin(0.023 * x - 0.031 * y + 2.0 + phase * 1.3)
        let v1 = valueNoise(x / 13.0, y / 13.0, 11)
        let v2 = valueNoise(x / 4.5, y / 4.5, 23)
        let block = hashP(Int(floor(x / 11.0)), Int(floor(y / 13.0)), 7) * 2.0 - 1.0
        let fine = sin(0.91 * x + 0.73 * y + phase) * cos(0.81 * y - 0.57 * x + phase * 1.3)
        let p = 0.5 + 0.16 * s1 + 0.10 * s2 + 0.20 * v1 + 0.12 * v2 + 0.16 * block + 0.04 * fine
        let t = min(max((p - 0.5) * 1.7 + 0.5, 0.0), 1.0)
        let lum = 0.02 * pow(100.0, t)
        let cr = 0.85 + 0.18 * sin(0.017 * x + 0.013 * y + 0.7 + phase)
        let cg = 0.95 + 0.08 * sin(0.011 * x - 0.019 * y + 2.1 + phase)
        let cb = 0.85 + 0.20 * cos(0.023 * x + 0.031 * y + 1.3 + phase)
        return (Float(lum * cr), Float(lum * cg), Float(lum * cb))
    }
}

/// Forward similarity transform reference → frame: q = c + s·R(θ)·(p − c) + t.
func testSimilarityMatrix(angleDegrees: Double, scale: Double, tx: Double, ty: Double,
                          w: Int, h: Int) -> [Double] {
    let a = angleDegrees * Double.pi / 180.0
    let c = cos(a), s = sin(a)
    let cx = Double(w) / 2.0, cy = Double(h) / 2.0
    let a00 = scale * c, a01 = -scale * s
    let a10 = scale * s, a11 = scale * c
    let txFull = cx + tx - (a00 * cx + a01 * cy)
    let tyFull = cy + ty - (a10 * cx + a11 * cy)
    return [a00, a01, txFull, a10, a11, tyFull, 0, 0, 1]
}

func testInvert3(_ m: [Double]) -> [Double] {
    let a = m[0], b = m[1], c = m[2]
    let d = m[3], e = m[4], f = m[5]
    let g = m[6], h = m[7], i = m[8]
    let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
    let invDet = 1.0 / det
    return [
        (e * i - f * h) * invDet, (c * h - b * i) * invDet, (b * f - c * e) * invDet,
        (f * g - d * i) * invDet, (a * i - c * g) * invDet, (c * d - a * f) * invDet,
        (d * h - e * g) * invDet, (b * g - a * h) * invDet, (a * e - b * d) * invDet
    ]
}

func testApply3(_ m: [Double], _ x: Double, _ y: Double) -> (Double, Double) {
    let w = m[6] * x + m[7] * y + m[8]
    return ((m[0] * x + m[1] * y + m[2]) / w, (m[3] * x + m[4] * y + m[5]) / w)
}

func testFrameCount(w: Int, h: Int, k: Float, clip: Float,
                    inverse: ((Double, Double) -> (Double, Double))? = nil,
                    scene: SynthScene? = nil, noise: Bool = false, noiseScale: Float = 1.0,
                    seed: UInt64 = 1, exif: Bool = false) -> HDRMergeFrame {
    let sc = scene ?? SynthScene(seed: 1)
    var rng = TestRng(seed &* 0x9E37_79B9 &+ 17)
    let n = w * h
    var rgb = [Float](repeating: 0, count: n * 3)
    for y in 0..<h {
        for x in 0..<w {
            var px = Double(x) + 0.5
            var py = Double(y) + 0.5
            if let inv = inverse {
                let q = inv(px, py)
                px = q.0; py = q.1
            }
            var (r, g, b) = sc.rgb(px, py)
            r *= k; g *= k; b *= k
            if noise {
                let sr = (1e-6 * max(r, 0) + 1e-9).squareRoot()
                let sg = (1e-6 * max(g, 0) + 1e-9).squareRoot()
                let sb = (1e-6 * max(b, 0) + 1e-9).squareRoot()
                r += sr * noiseScale * rng.gauss()
                g += sg * noiseScale * rng.gauss()
                b += sb * noiseScale * rng.gauss()
            }
            r = min(max(r, 0), clip)
            g = min(max(g, 0), clip)
            b = min(max(b, 0), clip)
            let o = (y * w + x) * 3
            rgb[o] = r; rgb[o + 1] = g; rgb[o + 2] = b
        }
    }
    return HDRMergeFrame(width: w, height: h, rgb: rgb,
                         exposureTime: exif ? Double(k) : nil,
                         iso: exif ? 100.0 : nil,
                         fNumber: exif ? 8.0 : nil)
}

func testLog2Error(_ got: Float, _ want: Float, eps: Float = 1e-4) -> Float {
    let a = Double(max(got, 0) + eps)
    let b = Double(max(want, 0) + eps)
    return Float(abs(log2(a / b)))
}

func testMedian(_ vals: [Float]) -> Float {
    if vals.isEmpty { return .nan }
    let s = vals.sorted()
    return s[s.count / 2]
}

func testPercentile(_ vals: [Float], _ p: Float) -> Float {
    if vals.isEmpty { return .nan }
    let s = vals.sorted()
    let idx = min(s.count - 1, max(0, Int(Float(s.count - 1) * p)))
    return s[idx]
}

/// A single scalar pixel from a float RGB frame array.
func testMaxc(_ rgb: [Float], _ p: Int) -> Float {
    max(rgb[p * 3], max(rgb[p * 3 + 1], rgb[p * 3 + 2]))
}
