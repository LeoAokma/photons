import XCTest
import Foundation
@testable import PhotonsCore

/// 786 — vignette row-detrended fallback + residual lateral CA after the file's lens profile.
final class Optics786AcceptanceTests: XCTestCase {

    // MARK: - synthetic helpers

    /// CPU copy of `s3_vignette.metal`'s gain at normalised radius `d` (corner = 1).
    private func gainModel(d: Double, amount: Double, midpoint: Double, feather: Double) -> Double {
        let inner = min(1.0, max(0.0, midpoint / 100.0))
        let f = min(3.5, max(0.02, feather / 100.0))
        let hw = max(f * 0.5 * (1.0 - inner), 0.002)
        let lo = inner - hw
        let hi = inner + hw
        let t = min(1.0, max(0.0, (d - lo) / (hi - lo)))
        let s = t * t * (3.0 - 2.0 * t)
        return min(4.0, max(0.0, 1.0 + amount / 100.0 * s))
    }

    /// Continuous scene in normalized radius ρ ∈ [0, 1.1] (same rings scene as 637).
    private func scene(_ x: Double, _ y: Double, cx: Double, cy: Double, halfDiagonal: Double) -> Double {
        let u = (x - cx) / halfDiagonal
        let v = (y - cy) / halfDiagonal
        let rho = (u * u + v * v).squareRoot()
        let theta = atan2(v, u)
        let rings = sin(150.0 * rho * rho)
        let angular = sin(5.0 * theta + 11.0 * rho)
        return 0.5 + 0.34 * rings + 0.08 * angular
    }

    /// 637 synthetic CA buffer: green = F(p), red/blue sampled at c + (p−c)/(1+α).
    private func syntheticCAImage(width: Int = 512, height: Int = 384,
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
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-786")
    }

    // MARK: - ① 缩放带场景：primary 失败后走逐行去趋势回退（794 扩范围后换 5 带 fixture）

    func testHorizonSceneFallsBackToRowDetrendedVignette() throws {
        let width = 384, height = 256
        let norm = 0.5 * hypot(Double(width), Double(height))
        let cx = Double(width) / 2.0
        let cy = Double(height) / 2.0
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let yy = (Double(y) + 0.5) / Double(height)
            let sy = yy < 0.20 ? 0.18 : (yy < 0.38 ? 0.60 : (yy < 0.55 ? 0.04 : (yy < 0.75 ? 0.35 : 0.02)))
            let dy = Double(y) + 0.5 - cy
            for x in 0..<width {
                let dx = Double(x) + 0.5 - cx
                let theta = atan2(dy, dx)
                let d = hypot(dx, dy) / norm
                let sceneValue = sy * (1.0 + 0.2 * sin(3.0 * theta + 0.7))
                let observed = sceneValue / gainModel(d: d, amount: 35, midpoint: 55, feather: 100)
                let o = (y * width + x) * 4
                rgba[o] = Float16(observed)
                rgba[o + 1] = Float16(observed)
                rgba[o + 2] = Float16(observed)
                rgba[o + 3] = 1
            }
        }
        let img = LinearImage(width: width, height: height, rgba: rgba,
                              colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-786")
        let est = try XCTUnwrap(VignetteEstimator.estimate(from: img))
        print(String(format: "786 5-band 384x256: amount %.1f midpoint %.1f feather %.1f cornerGain %.4f residual %.5f samples %d",
                     est.amount, est.midpoint, est.feather, est.cornerGain, est.residual, est.samples))
        XCTAssertTrue((15.0...45.0).contains(est.amount), "amount \(est.amount)")
        XCTAssertTrue((40.0...70.0).contains(est.midpoint), "midpoint \(est.midpoint)")
        XCTAssertTrue((60.0...100.0).contains(est.feather), "feather \(est.feather)")
        XCTAssertLessThan(est.residual, 0.08)
    }

    // MARK: - ② 合成 profile 残差：应用 (1.004, 1, 1) 平面后估剩余 CA

    func testLensProfileResidualOnSyntheticCA() throws {
        let image = syntheticCAImage(redAlpha: 0.002, blueAlpha: -0.0015)

        let noProfile = try XCTUnwrap(LateralCAEstimator.estimate(from: image))
        print(String(format: "786 synthetic CA no profile: red %.6f blue %.6f scoreRed %.5f scoreBlue %.5f samples %d",
                     noProfile.red ?? .nan, noProfile.blue ?? .nan,
                     noProfile.scoreRed, noProfile.scoreBlue, noProfile.samples))
        XCTAssertEqual(noProfile.red ?? .nan, 0.002008, accuracy: 3e-4)
        XCTAssertEqual(noProfile.blue ?? .nan, -0.001525, accuracy: 3e-4)

        let profile = LensProfile(planes: [
            LensWarpPlane(kr0: 1.004, kr1: 0, kr2: 0, kr3: 0),
            .identity,
            .identity,
        ])
        XCTAssertTrue(profile.requiresOwnWarp)
        let est = try XCTUnwrap(LateralCAEstimator.estimate(from: image, lensProfile: profile),
                                "有 profile 时仍应给出残差色差估计")
        let expectedRed = (1.0 + 0.002) / 1.004 - 1.0
        print(String(format: "786 synthetic CA profile 1.004: red %.6f blue %.6f expectedRed %.6f scoreRed %.5f scoreBlue %.5f samples %d",
                     est.red ?? .nan, est.blue ?? .nan, expectedRed,
                     est.scoreRed, est.scoreBlue, est.samples))
        XCTAssertEqual(est.red ?? .nan, expectedRed, accuracy: 3e-4)
        XCTAssertEqual(est.blue ?? .nan, -0.0015, accuracy: 3e-4)
    }

    // MARK: - ③ 真文件验收 1905994697

    func testReal1905994697VignetteAndResidualCA() throws {
        let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW_1905994697"]
            ?? NSString(string: "~/Desktop/test/1905994697.dng").expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("1905994697.dng not found at \(path)")
        }
        let url = URL(fileURLWithPath: path)
        let img = try RAWDecoder().decode(url, options: DecodeOptions(decoderVersion: nil, scale: 0.5)).oriented()
        let profile = try XCTUnwrap(LensProfile.read(from: url), "1905994697 应读到 DNG WarpRectilinear profile")
        XCTAssertTrue(profile.requiresOwnWarp)
        XCTAssertEqual(profile.planes.count, 3)

        let ca = try XCTUnwrap(LateralCAEstimator.estimate(from: img, lensProfile: profile),
                               "1905994697 应用 profile 后应能估出残差色差")
        let redSlider = ca.red.map { OpticsGroup.sliderPosition(forAlpha: $0) }
        let blueSlider = ca.blue.map { OpticsGroup.sliderPosition(forAlpha: $0) }
        print(String(format: "786 1905994697 CA profile: red %@ slider %@ blue %@ slider %@ scoreRed %.4f scoreBlue %.4f samples %d",
                     ca.red.map { String(format: "%.6f", $0) } ?? "nil",
                     redSlider.map { String(format: "%+.1f", $0) } ?? "nil",
                     ca.blue.map { String(format: "%.6f", $0) } ?? "nil",
                     blueSlider.map { String(format: "%+.1f", $0) } ?? "nil",
                     ca.scoreRed, ca.scoreBlue, ca.samples))
        let red = try XCTUnwrap(ca.red, "red 残差应可测")
        XCTAssertTrue((-6.5...(-4.0)).contains(OpticsGroup.sliderPosition(forAlpha: red)),
                      "red slider \(OpticsGroup.sliderPosition(forAlpha: red))")
        XCTAssertNil(ca.blue, "blue 原型为 nil，blue=\(String(describing: ca.blue))")

        let noProfile = LateralCAEstimator.estimate(from: img)
        print(String(format: "786 1905994697 CA no profile: %@",
                     noProfile.map { "red \(String(describing: $0.red)) blue \(String(describing: $0.blue)) scoreRed \(String(format: "%.4f", $0.scoreRed)) scoreBlue \(String(format: "%.4f", $0.scoreBlue)) samples \($0.samples)" } ?? "nil"))
        // The estimator returns a score wrapper even when neither channel passes the |α| gate.
        XCTAssertNil(noProfile?.red, "不传 profile 时原始缓冲上 red 应无可测色差")
        XCTAssertNil(noProfile?.blue, "不传 profile 时原始缓冲上 blue 应无可测色差")

        let vig = try XCTUnwrap(VignetteEstimator.estimate(from: img),
                                "1905994697 应检测出暗角")
        print(String(format: "786 1905994697 vignette: amount %.1f midpoint %.1f feather %.1f cornerGain %.4f residual %.5f samples %d",
                     vig.amount, vig.midpoint, vig.feather, vig.cornerGain, vig.residual, vig.samples))
        XCTAssertTrue((100.0...170.0).contains(vig.amount), "amount \(vig.amount)")
        XCTAssertTrue((60.0...85.0).contains(vig.midpoint), "midpoint \(vig.midpoint)")
        XCTAssertGreaterThanOrEqual(vig.feather, 280.0)
        XCTAssertGreaterThanOrEqual(vig.cornerGain, 1.8)
        XCTAssertLessThanOrEqual(vig.residual, 0.12)
    }
}
