import CoreImage
import XCTest
@testable import PhotonsPanorama

final class LCCSinglePhotoScorerTests: XCTestCase {
    private let sensor = SensorSize(width: 43.8, height: 32.9, source: "test")
    private func lens() throws -> LCCOrientedField {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Sources/PhotonsPanorama/Profiles/43xl-2i-cfv100c.photonslcc")
        let profile = try LCCProfileCodec.decode(Data(contentsOf: url))
        return try LCCOrientedField(field: LCCCorrectionField(profile: profile, orientation: .landscape), bodyOrientation: .degrees0)
    }

    private func proxy(field: LCCOrientedField, offset: CGPoint, sideLight: Bool) throws -> PanoramaRaster {
        var pixels = [Float]()
        for y in 0..<36 {
            for x in 0..<48 {
                let u = (Double(x)+0.5)/48, v = (Double(y)+0.5)/36
                let coord = CGPoint(x: (u-0.5)*sensor.width - offset.x, y: (0.5-v)*sensor.height - offset.y)
                let gain = try XCTUnwrap(field.gain(at: coord))
                let value = 0.25 * (sideLight ? exp2(1.5*(u-0.5)) : 1)
                pixels.append(contentsOf: [Float(value/gain.x),Float(value/gain.y),Float(value/gain.z),1])
            }
        }
        let image = CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: 48*16,
                            size: CGSize(width: 48, height: 36), format: .RGBAf, colorSpace: PanoramaEngine.linearSpace)
        return PanoramaRaster(image: image, context: PanoramaEngine().context, width: 48, height: 36)
    }

    func testCorrectedWhitePlateKeepsFractionalLegacyOffsetAndFullStrength() throws {
        let field = try lens(), origin = CGPoint(x: -6.3, y: 3.5)
        let raster = try proxy(field: field, offset: origin, sideLight: false)
        let result = try XCTUnwrap(LCCSinglePhotoScorer.solve(raster: raster, sensor: sensor, field: field,
            xRange: -12...12, yRange: -12...12, legacyOffset: origin, cancellation: .init()))
        XCTAssertTrue(result.usesLegacy); XCTAssertEqual(result.offsetMM, origin)
        XCTAssertEqual(result.candidates.count, 1); XCTAssertEqual(result.strength, 1)
    }

    func testDirectionalLightRecoversOpticalOriginAtMechanicalStop() throws {
        let field = try lens(), origin = CGPoint(x: -8.3, y: 4)
        let raster = try proxy(field: field, offset: origin, sideLight: true)
        let result = try XCTUnwrap(LCCSinglePhotoScorer.solve(raster: raster, sensor: sensor, field: field,
            xRange: -8.3...8, yRange: -8...8, legacyOffset: nil, cancellation: .init()))
        XCTAssertFalse(result.usesLegacy); XCTAssertEqual(result.bestOffsetMM, origin)
        XCTAssertTrue(result.candidates.allSatisfy { (-8.3...8).contains($0.offsetMM.x) && (-8...8).contains($0.offsetMM.y) })
        let cancelled = PanoramaCancellation(); cancelled.cancel()
        XCTAssertThrowsError(try LCCSinglePhotoScorer.solve(raster: raster, sensor: sensor, field: field,
            xRange: -8...8, yRange: -8...8, legacyOffset: nil, cancellation: cancelled)) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testAnUnmeasuredPositionOrBlackPreviewDefersToTheFallback() throws {
        let field = try lens(), origin = CGPoint(x: 0, y: 0)
        let raster = try proxy(field: field, offset: origin, sideLight: true)
        XCTAssertNil(try LCCSinglePhotoScorer.solve(raster: raster, sensor: sensor, field: field,
            xRange: 100...102, yRange: 90...100, legacyOffset: nil, cancellation: .init()))
        let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 48, height: 36))
        let dark = PanoramaRaster(image: black, context: PanoramaEngine().context, width: 48, height: 36)
        XCTAssertNil(try LCCSinglePhotoScorer.solve(raster: dark, sensor: sensor, field: field,
            xRange: -8...8, yRange: -8...8, legacyOffset: origin, cancellation: .init()))
    }

    func testSeparatedPeersRetainBothSidesButConcentratedNeighborsUseFullStrength() throws {
        let xs = [-16, -12, -8, -4, 0, 4, 8, 12, 16]
        let candidates = xs.map { LCCSinglePhotoScorer.Candidate(offsetMM: CGPoint(x: $0, y: 0), profileScale: 1, weight: 1) }
        let concentrated = try XCTUnwrap(LCCSinglePhotoScorer.select(candidates,scores: [2, 1, 0.05, 0, 0.03, 1, 2, 3, 4]))
        XCTAssertEqual(concentrated.strength,1); XCTAssertEqual(concentrated.candidates.count,1)
        XCTAssertEqual(concentrated.offsetMM.x,-4)
        let tied = try XCTUnwrap(LCCSinglePhotoScorer.select(candidates,scores: [2, 0, 1, 2, 3, 2, 1, 0, 2]))
        XCTAssertEqual(tied.strength,0.85); XCTAssertEqual(tied.candidates.count,2)
        XCTAssertEqual(tied.offsetMM.x,0,accuracy:1e-8)
        XCTAssertEqual(tied.spreadMM,12,accuracy:1e-6)
        XCTAssertEqual(Set(tied.candidates.map { $0.offsetMM.x }),Set([-12,12]))
        let broad = try XCTUnwrap(LCCSinglePhotoScorer.select(candidates,scores: Array(repeating: 0, count: xs.count)))
        XCTAssertLessThanOrEqual(broad.candidates.count,8)
        XCTAssertTrue(broad.candidates.contains { $0.offsetMM.x == -16 })
        XCTAssertTrue(broad.candidates.contains { $0.offsetMM.x == 16 })
        XCTAssertEqual(broad.candidates.map(\.weight).reduce(0,+),1,accuracy:1e-10)
    }

    func testWeakSceneEvidenceFavorsMeasuredCenterButHonorsReadingsAndStrongSignals() {
        let candidates = [0, 20, -20].map {
            LCCSinglePhotoScorer.Candidate(offsetMM: CGPoint(x:$0, y:0), profileScale:1, weight:1)
        }
        // A slight residual dip at +20 mm should not beat a comparable central field
        // simply because the whole range was rescaled to unit contrast.
        let noisy = [5.001, 5.0, 5.04]
        let weak = LCCSinglePhotoScorer.sceneScores(candidates, curvature:noisy, chroma:noisy, hasReading:false)
        XCTAssertLessThan(weak[0], weak[1])
        let guided = LCCSinglePhotoScorer.sceneScores(candidates, curvature:noisy, chroma:noisy, hasReading:true)
        XCTAssertGreaterThan(guided[0], guided[1])
        let clear = [5.0, 1.0, 6.0]
        let strong = LCCSinglePhotoScorer.sceneScores(candidates, curvature:clear, chroma:clear, hasReading:false)
        XCTAssertEqual(strong, LCCSinglePhotoScorer.sceneScores(candidates, curvature:clear, chroma:clear, hasReading:true))
        XCTAssertEqual(strong[1], 0)
    }

    func testColorGradientsCanResolveFlatCurvatureOnlyWithinMeasuredPositions() {
        let candidates = [0, 8, -8].map {
            LCCSinglePhotoScorer.Candidate(offsetMM: CGPoint(x:0,y:$0), profileScale:1, weight:1)
        }
        let curvature = [4.001, 4.002, 4.01], color = [2.0, 1.0, 2.0]
        let scores = LCCSinglePhotoScorer.sceneScores(candidates, curvature:curvature, chroma:color, hasReading:false)
        XCTAssertLessThan(scores[1], scores[0])
        let offAxis = candidates.map {
            LCCSinglePhotoScorer.Candidate(offsetMM:CGPoint(x:6,y:$0.offsetMM.y),profileScale:1,weight:1)
        }
        XCTAssertEqual(LCCSinglePhotoScorer.sceneScores(offAxis, curvature:curvature, chroma:color, hasReading:false),
                       LCCSinglePhotoScorer.sceneScores(offAxis, curvature:curvature, chroma:color, hasReading:true))
    }
}
