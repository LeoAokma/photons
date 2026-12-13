import CoreImage
import XCTest
@testable import PhotonsPanorama

final class LCCSinglePhotoScorerTests: XCTestCase {
    private let sensor = SensorSize(width: 43.8, height: 32.9, source: "test")
    private func lens(_ id: String = "43xl-2i") throws -> LCCOrientedField {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Sources/PhotonsPanorama/Profiles/\(id)-cfv100c.photonslcc")
        let profile = try LCCProfileCodec.decode(Data(contentsOf: url))
        return try LCCOrientedField(field: LCCCorrectionField(profile: profile, orientation: .landscape), bodyOrientation: .degrees0)
    }

    private func proxy(field: LCCOrientedField, offset: CGPoint, sideLight: Bool, texture: Bool = false) throws -> PanoramaRaster {
        var pixels = [Float]()
        for y in 0..<36 {
            for x in 0..<48 {
                let u = (Double(x)+0.5)/48, v = (Double(y)+0.5)/36
                let coord = CGPoint(x: (u-0.5)*sensor.width - offset.x, y: (0.5-v)*sensor.height - offset.y)
                let gain = try XCTUnwrap(field.gain(at: coord))
                var scene = SIMD3<Double>(repeating:0.25 * (sideLight ? exp2(1.5*(u-0.5)) : 1))
                if texture {
                    let i = Double(x), j = Double(y)
                    scene *= exp2(0.75*sin(0.7*i+0.3*j)+0.46*cos(0.41*i-1.07*j))
                    scene.x *= exp2(0.45*sin(0.29*i-0.5*j))
                    scene.z *= exp2(0.35*cos(0.21*i+0.4*j))
                }
                let rgb = scene/gain
                pixels.append(contentsOf: [Float(rgb.x),Float(rgb.y),Float(rgb.z),1])
            }
        }
        let image = CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: 48*16,
                            size: CGSize(width: 48, height: 36), format: .RGBAf, colorSpace: PanoramaEngine.linearSpace)
        return PanoramaRaster(image: image, context: PanoramaEngine().context, width: 48, height: 36)
    }

    func testWeakTelephotoUsesOneMeasuredPositionWithoutChangingRedOrFalloff() throws {
        let field = try lens("120aa")
        let raster = try proxy(field:field,offset:CGPoint(x:-4,y:3),sideLight:false,texture:true)
        let r = try XCTUnwrap(LCCSinglePhotoScorer.solve(raster:raster,sensor:sensor,field:field,
            xRange:-25...25,yRange:-45...25,legacyOffset:.zero,cancellation:.init()))
        XCTAssertLessThanOrEqual(hypot(r.offsetMM.x,r.offsetMM.y),5)
        let offsets = try XCTUnwrap(r.weightedOffsets)
        XCTAssertEqual(offsets,[.init(offsetMM:r.offsetMM,weight:1)])
        let map = LCCFrameGainField(field:field,offsets:offsets)
        for x in [-21.0,0,21] { for y in [-16.0,0,16] {
            let p = CGPoint(x:x,y:y), q = CGPoint(x:x-r.offsetMM.x,y:y-r.offsetMM.y)
            XCTAssertEqual(map.gain(at:p),field.gain(at:q))
            XCTAssertEqual(map.cameraGain(at:p),field.field.cameraGain(at:q))
        }}
    }

    func testWeakLensRejectsWrongSmoothCornerButAllowsClearLargeShift() throws {
        let field = try lens("120aa"), far = CGPoint(x:-20,y:-20)
        for origin in [CGPoint.zero,far] {
            let raster = try proxy(field:field,offset:origin,sideLight:false)
            let r = try XCTUnwrap(LCCSinglePhotoScorer.solve(raster:raster,sensor:sensor,field:field,
                xRange:-25...25,yRange:-45...25,legacyOffset:far,cancellation:.init()))
            XCTAssertEqual(r.offsetMM,origin)
            XCTAssertEqual(r.usesLegacy,origin == far)
        }
    }

    func testCorrectedWhitePlateKeepsFractionalLegacyOffsetAndFullStrength() throws {
        let field = try lens(), origin = CGPoint(x: -6.3, y: 3.5)
        let raster = try proxy(field: field, offset: origin, sideLight: false)
        let result = try XCTUnwrap(LCCSinglePhotoScorer.solve(raster: raster, sensor: sensor, field: field,
            xRange: -12...12, yRange: -12...12, legacyOffset: origin, cancellation: .init()))
        XCTAssertTrue(result.usesLegacy); XCTAssertEqual(result.offsetMM, origin)
        XCTAssertNil(result.weightedOffsets)
    }

    func testDirectionalLightRecoversOpticalOriginAtMechanicalStop() throws {
        let field = try lens(), origin = CGPoint(x: -8.3, y: 4)
        let raster = try proxy(field: field, offset: origin, sideLight: true)
        let result = try XCTUnwrap(LCCSinglePhotoScorer.solve(raster: raster, sensor: sensor, field: field,
            xRange: -8.3...8, yRange: -8...8, legacyOffset: nil, cancellation: .init()))
        XCTAssertFalse(result.usesLegacy); XCTAssertEqual(result.bestOffsetMM, origin)
        XCTAssertTrue((-8.3...8).contains(result.offsetMM.x) && (-8...8).contains(result.offsetMM.y))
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

    func testAmbiguityAveragesPositionsButNeverGainMapsOrUnmeasuredHoles() throws {
        let candidates = [-16, -12, -8, -4, 0, 4, 8, 12, 16].map { CGPoint(x:$0,y:0) }
        let concentrated = try XCTUnwrap(LCCSinglePhotoScorer.select(candidates,scores:[2,1,0.05,0,0.03,1,2,3,4]))
        XCTAssertNil(concentrated.weightedOffsets)
        XCTAssertEqual(concentrated.offsetMM.x,-4)
        let scores = [2.0,0,1,2,3,2,1,0,2]
        let tied = try XCTUnwrap(LCCSinglePhotoScorer.select(candidates,scores:scores))
        XCTAssertEqual(tied.offsetMM.x,0,accuracy:1e-8)
        XCTAssertEqual(tied.spreadMM,12,accuracy:1e-6)
        XCTAssertEqual(tied.weightedOffsets,[.init(offsetMM:tied.offsetMM,weight:1)])
        let region = LCCCoverageRegion([CGRect(x:-20,y:-5,width:12,height:10),CGRect(x:8,y:-5,width:12,height:10)])
        let footprint = LCCProfileFootprint(center:.zero,size:CGSize(width:2,height:2),region:region)
        let hole = try XCTUnwrap(LCCSinglePhotoScorer.select(candidates,scores:scores,footprint:footprint))
        XCTAssertEqual(abs(hole.offsetMM.x),12)
        XCTAssertEqual(hole.weightedOffsets,[.init(offsetMM:hole.offsetMM,weight:1)])
    }

    func testWeakSceneEvidenceFavorsMeasuredCenterButHonorsReadingsAndStrongSignals() {
        let candidates = [0, 20, -20].map {
            CGPoint(x:$0, y:0)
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
            CGPoint(x:0,y:$0)
        }
        let curvature = [4.001, 4.002, 4.01], color = [2.0, 1.0, 2.0]
        let scores = LCCSinglePhotoScorer.sceneScores(candidates, curvature:curvature, chroma:color, hasReading:false)
        XCTAssertLessThan(scores[1], scores[0])
        let offAxis = candidates.map {
            CGPoint(x:6,y:$0.y)
        }
        XCTAssertEqual(LCCSinglePhotoScorer.sceneScores(offAxis, curvature:curvature, chroma:color, hasReading:false),
                       LCCSinglePhotoScorer.sceneScores(offAxis, curvature:curvature, chroma:color, hasReading:true))
    }
}
