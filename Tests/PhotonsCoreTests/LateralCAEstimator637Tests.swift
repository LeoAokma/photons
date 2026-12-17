import XCTest
@testable import PhotonsCore

/// 637 — automatic lateral-CA estimator acceptance (029 §4.4 / §5.5 step 2, G6).
final class LateralCAEstimator637Tests: XCTestCase {

    // MARK: - synthetic scene

    /// Continuous scene in normalized radius ρ ∈ [0, 1.1]. Strong concentric rings give every
    /// point a radial edge; a mild angular modulation keeps the field from being purely 1-D.
    /// Defined in normalized coordinates so the same scene works at 512×384 and 2048×1536.
    private func scene(_ x: Double, _ y: Double, cx: Double, cy: Double, halfDiagonal: Double) -> Double {
        let u = (x - cx) / halfDiagonal
        let v = (y - cy) / halfDiagonal
        let rho = (u * u + v * v).squareRoot()
        let theta = atan2(v, u)
        let rings = sin(150.0 * rho * rho)
        let angular = sin(5.0 * theta + 11.0 * rho)
        return 0.5 + 0.34 * rings + 0.08 * angular
    }

    /// Build the synthetic lateral-CA buffer: green = F(p), red = F(c + (p−c)/(1+redAlpha)),
    /// blue = F(c + (p−c)/(1+blueAlpha)). Positive α therefore means that channel's image is
    /// **larger** than green's — the sign convention `OpticsGroup.caRed` / `caBlue` uses.
    private func syntheticImage(width: Int, height: Int,
                                redAlpha: Double, blueAlpha: Double) -> LinearImage {
        let cx = Double(width - 1) * 0.5
        let cy = Double(height - 1) * 0.5
        let halfDiagonal = (cx * cx + cy * cy).squareRoot()
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let dy = Double(y) - cy
            for x in 0..<width {
                let dx = Double(x) - cx
                let o = (y * width + x) * 4
                let g = scene(Double(x), Double(y), cx: cx, cy: cy, halfDiagonal: halfDiagonal)
                let r = scene(cx + dx / (1 + redAlpha), cy + dy / (1 + redAlpha),
                              cx: cx, cy: cy, halfDiagonal: halfDiagonal)
                let b = scene(cx + dx / (1 + blueAlpha), cy + dy / (1 + blueAlpha),
                              cx: cx, cy: cy, halfDiagonal: halfDiagonal)
                rgba[o] = Float16(min(max(r, 0), 1))
                rgba[o + 1] = Float16(min(max(g, 0), 1))
                rgba[o + 2] = Float16(min(max(b, 0), 1))
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-637")
    }

    private func flatImage(_ value: Float, width: Int = 256, height: Int = 192) -> LinearImage {
        var rgba = [Float16](repeating: Float16(value), count: width * height * 4)
        for i in stride(from: 3, to: rgba.count, by: 4) { rgba[i] = 1 }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-637")
    }

    /// Bilinear enlargement of an already-synthesized buffer, used by the stride/decimation test.
    private func upscaleBilinear(_ src: LinearImage, width: Int, height: Int) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        let sw = src.width, sh = src.height
        for y in 0..<height {
            let sy = ((Double(y) + 0.5) * Double(sh) / Double(height) - 0.5)
                .clamped(to: 0...Double(sh - 1))
            let y0 = Int(sy), y1 = min(y0 + 1, sh - 1)
            let fy = sy - Double(y0)
            for x in 0..<width {
                let sx = ((Double(x) + 0.5) * Double(sw) / Double(width) - 0.5)
                    .clamped(to: 0...Double(sw - 1))
                let x0 = Int(sx), x1 = min(x0 + 1, sw - 1)
                let fx = sx - Double(x0)
                let o = (y * width + x) * 4
                for c in 0..<4 {
                    let a = Double(src.rgba[(y0 * sw + x0) * 4 + c])
                    let b = Double(src.rgba[(y0 * sw + x1) * 4 + c])
                    let d = Double(src.rgba[(y1 * sw + x0) * 4 + c])
                    let e = Double(src.rgba[(y1 * sw + x1) * 4 + c])
                    let top = a * (1 - fx) + b * fx
                    let bottom = d * (1 - fx) + e * fx
                    rgba[o + c] = Float16(top * (1 - fy) + bottom * fy)
                }
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: src.colorSpace, decoderVersion: src.decoderVersion)
    }

    // MARK: - tests

    /// G6: synthetic red = 1.002 (+0.002) and blue = 0.9985 (−0.0015) must be measured to ±2e-4.
    func testSyntheticRedLargerBlueSmaller() throws {
        let image = syntheticImage(width: 512, height: 384, redAlpha: 0.002, blueAlpha: -0.0015)
        let est = try XCTUnwrap(LateralCAEstimator.estimate(from: image))
        print(String(format: "637 synthetic 512x384: red %.6f blue %.6f scoreRed %.5f scoreBlue %.5f samples %d",
                     est.red ?? .nan, est.blue ?? .nan, est.scoreRed, est.scoreBlue, est.samples))
        XCTAssertGreaterThan(est.samples, 0)
        XCTAssertEqual(est.red ?? .nan, 0.002, accuracy: 2e-4)
        XCTAssertEqual(est.blue ?? .nan, -0.0015, accuracy: 2e-4)
        XCTAssertGreaterThan(est.scoreRed, 0.5)
        XCTAssertGreaterThan(est.scoreBlue, 0.5)
    }

    /// Neutral R=G=B: peak is at α = 0, which the |α| < 1e-4 gate turns into "not measurable" for
    /// each channel (both fields nil; the estimator may stay non-nil with the scores reported).
    func testNeutralImageHasNoMeasurableCA() {
        let image = syntheticImage(width: 512, height: 384, redAlpha: 0, blueAlpha: 0)
        let est = LateralCAEstimator.estimate(from: image)
        if let est {
            print(String(format: "637 neutral 512x384: scoreRed %.5f scoreBlue %.5f samples %d",
                         est.scoreRed, est.scoreBlue, est.samples))
        }
        XCTAssertNil(est?.red)
        XCTAssertNil(est?.blue)
    }

    /// No edges anywhere → not enough samples → overall nil.
    func testFlatImageReturnsNil() {
        XCTAssertNil(LateralCAEstimator.estimate(from: flatImage(0.0)))
        XCTAssertNil(LateralCAEstimator.estimate(from: flatImage(0.5)))
    }

    /// 2048×1536 forces stride ≥ 1 (long edge > 2000) and still recovers the same α within ±5e-4.
    func testDecimationKeepsLargeImageFastAndFound() throws {
        let small = syntheticImage(width: 512, height: 384, redAlpha: 0.002, blueAlpha: -0.0015)
        let large = upscaleBilinear(small, width: 2048, height: 1536)
        let t0 = CFAbsoluteTimeGetCurrent()
        let est = try XCTUnwrap(LateralCAEstimator.estimate(from: large))
        let dt = CFAbsoluteTimeGetCurrent() - t0
        print(String(format: "637 large 2048x1536: red %.6f blue %.6f scoreRed %.5f scoreBlue %.5f samples %d time %.3f s",
                     est.red ?? .nan, est.blue ?? .nan, est.scoreRed, est.scoreBlue, est.samples, dt))
        XCTAssertEqual(est.red ?? .nan, 0.002, accuracy: 5e-4)
        XCTAssertEqual(est.blue ?? .nan, -0.0015, accuracy: 5e-4)
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
