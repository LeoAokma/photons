import XCTest
@testable import PhotonsCore

/// 784 — automatic vignette-correction estimator acceptance tests.
final class VignetteEstimatorTests: XCTestCase {

    // MARK: - synthetic helpers

    /// CPU copy of `s3_vignette.metal`'s gain at normalised radius `d` (corner = 1).
    private func gainModel(d: Double, amount: Double, midpoint: Double, feather: Double) -> Double {
        let inner = min(1.0, max(0.0, midpoint / 100.0))
        let f = min(1.0, max(0.02, feather / 100.0))
        let hw = max(f * 0.5 * (1.0 - inner), 0.002)
        let lo = inner - hw
        let hi = inner + hw
        let t = min(1.0, max(0.0, (d - lo) / (hi - lo)))
        let s = t * t * (3.0 - 2.0 * t)
        return min(4.0, max(0.0, 1.0 + amount / 100.0 * s))
    }

    /// Build the "already photographed with lens falloff" image: base scene `S(x, y)` divided by
    /// the correction gain `gainModel(amount, midpoint, feather)` at each pixel's radius.
    private func syntheticImage(width: Int = 384, height: Int = 256,
                                amount: Double, midpoint: Double, feather: Double,
                                orientation: ImageOrientation = .up,
                                scene: (Double, Double, Double) -> Double) -> LinearImage {
        let norm = 0.5 * hypot(Double(width), Double(height))
        let cx = Double(width) / 2.0
        let cy = Double(height) / 2.0
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let dy = Double(y) + 0.5 - cy
            for x in 0..<width {
                let dx = Double(x) + 0.5 - cx
                let d = hypot(dx, dy) / norm
                let gain = gainModel(d: d, amount: amount, midpoint: midpoint, feather: feather)
                let v = scene(dx, dy, d) / gain
                let o = (y * width + x) * 4
                rgba[o] = Float16(v)
                rgba[o + 1] = Float16(v)
                rgba[o + 2] = Float16(v)
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-784",
                           orientation: orientation)
    }

    private func flatGray(_ value: Double, width: Int = 384, height: Int = 256) -> LinearImage {
        var rgba = [Float16](repeating: Float16(value), count: width * height * 4)
        for i in stride(from: 3, to: rgba.count, by: 4) { rgba[i] = 1 }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-784")
    }

    // MARK: - tests

    func testRecoversKnownKernelFalloff() throws {
        let image = syntheticImage(amount: 30, midpoint: 40, feather: 80) { _, _, _ in 0.20 }
        let est = try XCTUnwrap(VignetteEstimator.estimate(from: image))
        print(String(format: "784 uniform 30/40/80: amount %.1f midpoint %.1f feather %.1f cornerGain %.4f residual %.5f samples %d",
                     est.amount, est.midpoint, est.feather, est.cornerGain, est.residual, est.samples))
        XCTAssertEqual(est.amount, 30, accuracy: 2)
        XCTAssertEqual(est.midpoint, 40, accuracy: 4)
        XCTAssertEqual(est.feather, 80, accuracy: 10)
        XCTAssertEqual(est.cornerGain, 1.30, accuracy: 0.03)
        XCTAssertLessThan(est.residual, 0.01)
        XCTAssertGreaterThan(est.samples, 0)
    }

    func testRecoversASecondKnownFalloff() throws {
        let image = syntheticImage(amount: 15, midpoint: 60, feather: 50) { _, _, _ in 0.20 }
        let est = try XCTUnwrap(VignetteEstimator.estimate(from: image))
        print(String(format: "784 uniform 15/60/50: amount %.1f midpoint %.1f feather %.1f cornerGain %.4f residual %.5f samples %d",
                     est.amount, est.midpoint, est.feather, est.cornerGain, est.residual, est.samples))
        XCTAssertEqual(est.amount, 15, accuracy: 2)
        XCTAssertEqual(est.midpoint, 60, accuracy: 5)
        XCTAssertEqual(est.feather, 50, accuracy: 15)
        XCTAssertLessThan(est.residual, 0.02)
    }

    func testAngularTextureStillRecoversTheFalloff() throws {
        let image = syntheticImage(amount: 20, midpoint: 50, feather: 100) { dx, dy, _ in
            let theta = atan2(dy, dx)
            return 0.20 * (0.75 + 0.25 * sin(3.0 * theta + 0.7))
        }
        let est = try XCTUnwrap(VignetteEstimator.estimate(from: image))
        print(String(format: "784 angular 20/50/100: amount %.1f midpoint %.1f feather %.1f cornerGain %.4f residual %.5f samples %d",
                     est.amount, est.midpoint, est.feather, est.cornerGain, est.residual, est.samples))
        XCTAssertEqual(est.amount, 20, accuracy: 3)
        XCTAssertLessThan(est.residual, 0.05)
    }

    func testFlatImageReturnsNil() {
        XCTAssertNil(VignetteEstimator.estimate(from: flatGray(0.18)))
    }

    func testBrighterCornersReturnNil() {
        // Multiply a uniform field by the (positive) correction gain: corners are brighter than
        // the centre, opposite to lens falloff, so the c >= 0 estimator must fit c ≈ 0 and refuse.
        let image = syntheticImage(amount: -30, midpoint: 40, feather: 80) { _, _, _ in 0.20 }
        XCTAssertNil(VignetteEstimator.estimate(from: image))
    }

    func testNonUprightOrTinyImageReturnsNil() {
        let rotated = syntheticImage(amount: 30, midpoint: 40, feather: 80,
                                     orientation: .rotated90CW) { _, _, _ in 0.20 }
        XCTAssertNil(VignetteEstimator.estimate(from: rotated))

        let tiny15 = syntheticImage(width: 15, height: 15, amount: 30, midpoint: 40, feather: 80) { _, _, _ in 0.20 }
        XCTAssertNil(VignetteEstimator.estimate(from: tiny15))
        let thinW = syntheticImage(width: 15, height: 64, amount: 30, midpoint: 40, feather: 80) { _, _, _ in 0.20 }
        XCTAssertNil(VignetteEstimator.estimate(from: thinW))
        let thinH = syntheticImage(width: 64, height: 15, amount: 30, midpoint: 40, feather: 80) { _, _, _ in 0.20 }
        XCTAssertNil(VignetteEstimator.estimate(from: thinH))
    }

    /// Real-image smoke probe, opt-in via `PHOTONS_TEST_RAW`. Reports numbers only, never asserts
    /// (a real photograph may legitimately have no fittable vignette).
    func testRealRawSmokeProbe() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"], !path.isEmpty else {
            throw XCTSkip("no RAW fixture; set PHOTONS_TEST_RAW")
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("RAW fixture not found at \(path)")
        }
        let image = try RAWDecoder().decodeForMeasurement(url, scale: 0.25)
        if let est = VignetteEstimator.estimate(from: image) {
            print(String(format: "784 real RAW smoke %@: amount %.1f midpoint %.1f feather %.1f cornerGain %.4f residual %.5f samples %d",
                         url.lastPathComponent, est.amount, est.midpoint, est.feather,
                         est.cornerGain, est.residual, est.samples))
        } else {
            print("784 real RAW smoke \(url.lastPathComponent): nil")
        }
    }
}
