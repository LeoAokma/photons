import XCTest
@testable import PhotonsPanorama
import PhotonsExtensions

final class LCCMixedGainTests: XCTestCase {
    func testAmbiguousCorrectionFreezesMeasuredChannelGainsWithoutRecordingAShift() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).dng")
        defer { try? FileManager.default.removeItem(at: url) }
        let fixtures = LCCCameraTests()
        try fixtures.fixture().dng().data.write(to: url)
        let sensor = SensorSize(width: 36, height: 24, source: "fixture")
        let source = try PanoramaSource(url: url, sensorOverride: sensor)
        let engine = PanoramaEngine()
        let input = try engine.prepareLCCImages(engine.singlePhoto(source))
        var profile = fixtures.profile()
        profile.camera = source.camera
        let fields = try LCCCorrectionEngine.fields(profile)
        let field = try XCTUnwrap(fields[.landscape])
        // At the centre these non-linear fields differ from the field at the mean
        // shift. The 0.15 weight left at unity models conservative correction.
        let offsets = [
            LCCWeightedOffset(offsetMM: CGPoint(x: -6, y: 0), weight: 0.425),
            LCCWeightedOffset(offsetMM: CGPoint(x: 6, y: 0), weight: 0.425)
        ]
        let corrected = try engine.applyingLCC(input, profile: profile, fields: fields,
            offsetMM: .zero, sensor: sensor, crop: false, rebuildSeams: false,
            cameraBody: .alpa12Max, weightedOffsets: offsets)
        let state = try XCTUnwrap(corrected.lccState)
        let map = try XCTUnwrap(state.cameraGains.first ?? nil)
        let restoredPlan = try JSONDecoder().decode(PanoramaSnapshot.self,
            from: JSONEncoder().encode(PanoramaSnapshot(plan: corrected))).plan()
        let restored = try XCTUnwrap(restoredPlan.lccState?.cameraGains.first ?? nil)
        let left = try XCTUnwrap(field.cameraGain(at: CGPoint(x: -6, y: 0)))
        let right = try XCTUnwrap(field.cameraGain(at: CGPoint(x: 6, y: 0)))
        for c in 0..<4 {
            let expected = pow(left[c] * right[c], 0.425)
            XCTAssertGreaterThan(expected, 1.03)
            XCTAssertEqual(Double(map.gain(0.5, 0.5)[c]), expected, accuracy: 1e-5)
        }
        XCTAssertEqual(restored.values, map.values)
        // A position outside measured coverage for either member gets unity.
        XCTAssertEqual(map.gain(0, 0.5), SIMD4<Float>(repeating: 1))
        XCTAssertFalse(state.complete)
        for plan in [corrected, restoredPlan] {
            let manifest = try JSONDecoder().decode(PanoramaManifest.self,
                from: PanoramaManifest(plan: plan).encoded())
            XCTAssertTrue(manifest.correctionApplied)
            XCTAssertNil(manifest.frames.first?.shiftMM)
            XCTAssertNil(manifest.profileOffsetMM)
        }
    }
}
