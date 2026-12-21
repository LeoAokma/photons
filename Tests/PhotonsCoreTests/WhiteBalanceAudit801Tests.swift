import XCTest
@testable import PhotonsCore

/// 801 — **白平衡求解器的两处口径**（报告表 5/6 行：F9 / F10）。
///
///   · **F9** — `WhiteBalanceSolver.gain` 的 tint 项是 `encoded = 1 + Δ/600`、`s = encoded²`，
///     但 `neutral()` 逆解用了 `Δ = 300·(√s − 1)`，只还原一半。这里按 `gain` 的正向口径造样本，
///     要求逆解逐点恢复 tint 与 temperature，残差回到量化误差量级。
///   · **F10** — `LightGroup.planckianRGB` 把温度夹在 15000 K，导致 15000/20000/50000 K 的
///     `gain` 完全相同；这里钉住 ≤15000 K 的旧值逐位不变、15000 K 连续、>15000 K 单调且与
///     `WhiteBalanceEstimate.matrix` 的 Bradford 方向一致，并要求 `neutral()` 能解出高色温样本。
final class WhiteBalanceAudit801Tests: XCTestCase {

    private let defaultReference = WhiteBalanceSolver.Reference(temperature: 6500, tint: 0)
    private let tintedReference = WhiteBalanceSolver.Reference(temperature: 6500, tint: 20)

    /// A scene-linear sample whose neutralisation under `gain(temperature:tint:reference:)` is
    /// exactly `(temperature, tint)`: the inverse of the model gain, scaled to a normal level.
    private func sample(for temperature: Double, tint: Double,
                        reference: WhiteBalanceSolver.Reference) -> RGBSample {
        let g = WhiteBalanceSolver.gain(temperature: temperature, tint: tint, reference: reference)
        return RGBSample(r: 0.5 / g.r, g: 0.5 / g.g, b: 0.5 / g.b)
    }

    private func assertTemperature(_ actual: Double, matches expected: Double,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(TemperatureScale.isWithinOneStep(actual, expected),
                      "solved \(actual) K is not on the requested mired bucket of \(expected) K",
                      file: file, line: line)
    }

    // MARK: - F9: tint inverse

    func testTintRoundTripThroughNeutralSolve() throws {
        for temperature in [3000.0, 4000.0, 6500.0, 9000.0] {
            for tint in [-150.0, -80.0, 0.0, 40.0, 100.0, 150.0] {
                let sample = sample(for: temperature, tint: tint, reference: tintedReference)
                let solve = try XCTUnwrap(
                    WhiteBalanceSolver.neutral(for: sample, reference: tintedReference),
                    "\(temperature) K / \(tint): no solution")
                let wb = solve.whiteBalance
                assertTemperature(try XCTUnwrap(wb.temperature),
                                  matches: temperature)
                XCTAssertEqual(try XCTUnwrap(wb.tint), tint, accuracy: 0.5,
                               "\(temperature) K / \(tint): tint must round-trip")
                XCTAssertLessThan(solve.residual, 0.005,
                                  "\(temperature) K / \(tint): residual \(solve.residual)")
            }
        }
    }

    func testDefaultReferenceRecoversPositiveTint() throws {
        // The report's reproduction: gain(4000, +40) made a sample whose solve came back as +20
        // because neutral() inverted s with /300 while gain() applies it with /600.
        let sample = sample(for: 4000, tint: 40, reference: defaultReference)
        let solve = try XCTUnwrap(WhiteBalanceSolver.neutral(for: sample, reference: defaultReference))
        assertTemperature(try XCTUnwrap(solve.whiteBalance.temperature), matches: 4000)
        XCTAssertEqual(try XCTUnwrap(solve.whiteBalance.tint), 40, accuracy: 0.5)
        XCTAssertLessThan(solve.residual, 0.005)
    }

    // MARK: - F10: >15000 K model

    func testGainIsNotFlatAbove15000Kelvin() {
        let reference = defaultReference
        let g15000 = WhiteBalanceSolver.gain(temperature: 15000, tint: 0, reference: reference)
        let g20000 = WhiteBalanceSolver.gain(temperature: 20000, tint: 0, reference: reference)
        let g50000 = WhiteBalanceSolver.gain(temperature: 50000, tint: 0, reference: reference)
        XCTAssertNotEqual(g20000.r, g15000.r, "15000 K and 20000 K must not share one gain")
        XCTAssertNotEqual(g50000.r, g20000.r, "20000 K and 50000 K must not share one gain")
        XCTAssertGreaterThan(g20000.r, g15000.r)
        XCTAssertGreaterThan(g50000.r, g20000.r)
        XCTAssertLessThan(g20000.b, g15000.b)
        XCTAssertLessThan(g50000.b, g20000.b)
    }

    func testHighTemperatureGainMonotonicAndMatchesBradfordDirection() {
        let reference = defaultReference
        let temperatures = [15000.0, 15001.0, 20000.0, 35000.0, 50000.0]
        var previousGainRB = -Double.infinity
        var previousMatrixRB = -Double.infinity
        for t in temperatures {
            let g = WhiteBalanceSolver.gain(temperature: t, tint: 0, reference: reference)
            let gainRB = g.r / g.b
            XCTAssertGreaterThan(gainRB, previousGainRB, "gain R/B must increase at \(t) K")
            previousGainRB = gainRB

            // The Bradford/working-RGB matrix path keeps moving in the same direction above 15000 K.
            if t >= 15000 {
                let m = WhiteBalanceEstimate.matrix(temperature: t, tint: 0)
                let matrixRB = m[0, 0] / m[2, 2]
                if t != 15001 {
                    XCTAssertGreaterThan(matrixRB, previousMatrixRB,
                                         "matrix R/B must increase at \(t) K")
                    previousMatrixRB = matrixRB
                }
            }
        }
    }

    func testLinearWhiteBelow15000IsBitIdenticalAndContinuousAt15000() {
        // Old `planckianRGB` / EOTF values captured before the 801 extension: ≤15000 K must keep
        // the exact same bits.
        let pinnedPlanckian: [(Double, (UInt64, UInt64, UInt64))] = [
            (3000, (4643176031446892544, 4640438696627221298, 4637435155441812480)),
            (6500, (4643176031446892544, 4643144720306844430, 4643001584105172996)),
            (15000, (4640574210772306713, 4641420940912093289, 4643176031446892544)),
        ]
        for (kelvin, expected) in pinnedPlanckian {
            let p = LightGroup.planckianRGB(kelvin)
            XCTAssertEqual(p.0.bitPattern, expected.0, "planckianRGB R at \(kelvin) K")
            XCTAssertEqual(p.1.bitPattern, expected.1, "planckianRGB G at \(kelvin) K")
            XCTAssertEqual(p.2.bitPattern, expected.2, "planckianRGB B at \(kelvin) K")
        }
        let pinnedLinear: [(Double, (UInt64, UInt64, UInt64))] = [
            (3000, (4607182418800017408, 4601611721925792745, 4594776871080034118)),
            (6500, (4607182418800017408, 4607111075844797382, 4606789142599116940)),
            (15000, (4602000967234668574, 4603681146919915026, 4607182418800017408)),
        ]
        for (kelvin, expected) in pinnedLinear {
            let w = WhiteBalanceSolver.linearWhite(kelvin)
            XCTAssertEqual(w.r.bitPattern, expected.0, "linearWhite R at \(kelvin) K")
            XCTAssertEqual(w.g.bitPattern, expected.1, "linearWhite G at \(kelvin) K")
            XCTAssertEqual(w.b.bitPattern, expected.2, "linearWhite B at \(kelvin) K")
        }

        // Continuous at 15000 K: neither side jumps.
        let at = WhiteBalanceSolver.linearWhite(15000)
        let justBelow = WhiteBalanceSolver.linearWhite(14999.999)
        let justAbove = WhiteBalanceSolver.linearWhite(15000.001)
        XCTAssertEqual(at.r, justBelow.r, accuracy: 1e-6)
        XCTAssertEqual(at.g, justBelow.g, accuracy: 1e-6)
        XCTAssertEqual(at.b, justBelow.b, accuracy: 1e-6)
        XCTAssertEqual(at.r, justAbove.r, accuracy: 1e-6)
        XCTAssertEqual(at.g, justAbove.g, accuracy: 1e-6)
        XCTAssertEqual(at.b, justAbove.b, accuracy: 1e-6)
    }

    func testHighTemperatureNeutralRoundTrip() throws {
        for temperature in [15000.0, 15001.0, 20000.0, 35000.0, 50000.0] {
            for tint in [0.0, 40.0] {
                let sample = sample(for: temperature, tint: tint, reference: defaultReference)
                let solve = try XCTUnwrap(
                    WhiteBalanceSolver.neutral(for: sample, reference: defaultReference),
                    "\(temperature) K / \(tint): no solution")
                let wb = solve.whiteBalance
                let solvedTemperature = try XCTUnwrap(wb.temperature)
                assertTemperature(solvedTemperature, matches: temperature)
                XCTAssertEqual(try XCTUnwrap(wb.tint), tint, accuracy: 0.5,
                               "\(temperature) K / \(tint): tint round-trip")
                XCTAssertLessThan(solve.residual, 0.005,
                                  "\(temperature) K / \(tint): residual \(solve.residual)")
                if temperature < 50000 {
                    XCTAssertFalse(solve.clamped,
                                   "\(temperature) K / \(tint): interior solve must not clamp")
                }
            }
        }
    }
}
