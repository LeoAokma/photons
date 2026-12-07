import XCTest
@testable import PhotonsPanorama

final class LCCOverlapEdgeTests: XCTestCase {
    private func plate(shift: CGPoint, scale: Double = 1,
                       transmission: (Double, Double) -> Double = { _, _ in 1 }) -> LCCProfileCapture {
        var plate = LCCProfileTests().sample().captures[0]
        plate.sensorWidth = 32
        plate.sensorHeight = 32
        plate.shiftX = shift.x
        plate.shiftY = shift.y
        let centers = (0..<64).map { (Double($0) + 0.5) / 2 - 16 }
        let ys = Array(centers.reversed())
        var values: [Float] = []
        for y in ys {
            for x in centers {
                let radius = hypot(x + shift.x, y + shift.y)
                let green = Float(scale * exp(-radius * radius / 270) * transmission(x, y))
                values += [green * 0.8, green, green * 0.7, green * 0.99]
            }
        }
        plate.grid = .init(x: centers, y: ys, channels: ["R","G1","B","G2"],
                           values: LCCMeasurementGrid.pack(values), space: "camera-cfa-normalized-v2")
        return plate
    }

    private func field(_ plates: [LCCProfileCapture]) throws -> LCCCorrectionField {
        var profile = LCCProfileTests().sample()
        profile.captures = plates
        return try LCCCorrectionField(profile: profile, orientation: .landscape)
    }

    func testCleanOverlapWinsAgainstTwoObstructedEdgesAndIndependentExposure() throws {
        let clean = plate(shift: .zero, scale: 0.6)
        let shifted = CGPoint(x: 0, y: 20)
        let blocked = plate(shift: shifted) { _, y in y < -12 ? 0.003 : 1 }
        let second = plate(shift: shifted, scale: 1.3) { _, y in y < -12 ? 0.01 : 1 }
        let result = try field([blocked, clean, second])
        let reverse = try field([second, clean, blocked])
        let reference = try field([clean])
        // At the blocked strip all three plates cover the point; only one is clear.
        for y in [5.0, 6, 7] {
            let p = CGPoint(x: 0, y: y)
            let expected = try XCTUnwrap(reference.cameraGain(at: p))
            let actual = try XCTUnwrap(result.cameraGain(at: p))
            for channel in 0..<4 {
                XCTAssertEqual(actual[channel], expected[channel], accuracy: 0.012)
                XCTAssertEqual(actual[channel], try XCTUnwrap(reverse.cameraGain(at:p))[channel], accuracy: 1e-10)
            }
        }
        XCTAssertNotNil(result.gain(at: CGPoint(x: 0, y: 32)))
    }

    func testObstructedStripRetainsItsOnlyMeasurementBeyondTheOverlap() throws {
        let offset = CGPoint(x: 20, y: 20)
        let edge = plate(shift: offset) { _, y in y < -12 ? 0.008 : 1 }
        let single = try field([edge])
        let combined = try field([plate(shift:.zero), edge])
        // Past the right edge of the other plate both sample points have the same
        // sole source. Taking a ratio cancels the fields' different optical references.
        let dark = CGPoint(x:26, y:6), light = CGPoint(x:26, y:12)
        let expected = try XCTUnwrap(single.gain(at:dark)).y / XCTUnwrap(single.gain(at:light)).y
        let actual = try XCTUnwrap(combined.gain(at:dark)).y / XCTUnwrap(combined.gain(at:light)).y
        XCTAssertEqual(actual, expected, accuracy: 0.0001)
        XCTAssertGreaterThan(actual, 50)
    }

    func testPartialSideObstructionPreservesSharedOpticalFalloffAndSoleCoverage() throws {
        let left = plate(shift: .zero)
        let right = plate(shift: CGPoint(x: 20, y: 0)) { x, y in x < -12 && y > 0 ? 0.002 : 1 }
        let result = try field([left, right])
        let clear = try field([left, plate(shift: CGPoint(x: 20, y: 0))])
        for p in [CGPoint(x:6,y:8), CGPoint(x:6,y:-8), CGPoint(x:32,y:8)] {
            XCTAssertEqual(try XCTUnwrap(result.gain(at:p)).y, try XCTUnwrap(clear.gain(at:p)).y, accuracy:0.005)
        }
        XCTAssertGreaterThan(try XCTUnwrap(result.gain(at:CGPoint(x:32,y:8))).y, 35)

        let shadow: (Double,Double) -> Double = { _, y in y < -12 ? 0.002 : 1 }
        let single = try field([plate(shift:.zero, transmission:shadow)])
        let both = try field([plate(shift:.zero, transmission:shadow), plate(shift:.zero, scale:0.4, transmission:shadow)])
        let p = CGPoint(x:0,y:-14)
        XCTAssertGreaterThan(try XCTUnwrap(single.gain(at:p)).y, 100)
        XCTAssertEqual(try XCTUnwrap(both.gain(at:p)).y, try XCTUnwrap(single.gain(at:p)).y, accuracy:0.001)
    }
}
