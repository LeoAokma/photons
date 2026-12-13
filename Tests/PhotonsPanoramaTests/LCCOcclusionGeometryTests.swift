import CoreImage
import XCTest
@testable import PhotonsPanorama

final class LCCOcclusionGeometryTests: XCTestCase {
    private let sensor = SensorSize(width:43.8,height:32.9,source:"CFV")
    private func field() throws -> LCCOrientedField {
        let url = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/PhotonsPanorama/Profiles/120aa-cfv100c.photonslcc")
        let profile = try LCCProfileCodec.decode(Data(contentsOf:url))
        return try LCCOrientedField(field:LCCCorrectionField(profile:profile,orientation:.landscape),bodyOrientation:.degrees0)
    }

    private func solve(_ green: [Double], _ field: LCCOrientedField) throws -> CGPoint? {
        let boundary = LCCOcclusionGeometry.boundary(green:green,width:48,height:36,sensor:sensor)
        let footprint = LCCProfileFootprint(center:.zero, size:CGSize(width:sensor.width,height:sensor.height),region:field.region)
        return try LCCOcclusionGeometry.solve(boundary, field:field, footprint:footprint,
                                              xRange:-25...25,yRange:-45...25,cancellation:.init())
    }

    func testOpposingArcsLocateTheAxisEvenWithBlackSensorSamples() throws {
        let field = try field()
        for x in [-25.0, 25.0] {
            let truth = CGPoint(x:x,y:-35)
            var green = [Double]()
            for y in 0..<36 { for x in 0..<48 {
                let p = CGPoint(x:((Double(x)+0.5)/48-0.5)*sensor.width-truth.x,
                                y:(0.5-(Double(y)+0.5)/36)*sensor.height-truth.y)
                let gain = try XCTUnwrap(field.gain(at:p))
                green.append(gain.y > 256 ? 0 : 0.25 / gain.y)
            }}
            let offset = try XCTUnwrap(solve(green,field))
            XCTAssertEqual(offset.x,truth.x,accuracy:2)
            XCTAssertEqual(offset.y,truth.y,accuracy:2)
        }
    }

    func testNoArcForWallRectangleOrBlackFrame() throws {
        let field = try field()
        XCTAssertNil(try solve(Array(repeating:0.0,count:48*36),field))
        XCTAssertNil(try solve((0..<48*36).map { $0%48 < 9 ? 0 : 0.2 },field))
        XCTAssertNil(try solve((0..<48*36).map { $0%48 < 9 && $0/48 < 9 ? 0 : 0.2 },field))
        XCTAssertNil(try solve((0..<48*36).map { $0%48 + $0/48 < 8 ? 0 : 0.2 },field))
        let token = PanoramaCancellation()
        token.cancel()
        XCTAssertThrowsError(try LCCOcclusionGeometry.measuredCircle(field:field,cancellation:token))
    }

    func testCutoffOnlyLocatesAxisAndNeverChangesCalibration() throws {
        let field = try field(), truth = CGPoint(x:25, y:-35)
        var pixels = [Float]()
        for y in 0..<36 { for x in 0..<48 {
            let p = CGPoint(x:((Double(x)+0.5)/48-0.5)*sensor.width-truth.x,
                            y:(0.5-(Double(y)+0.5)/36)*sensor.height-truth.y)
            let g = try XCTUnwrap(field.gain(at:p))
            let v = g.y > 256 ? 0.0 : 0.25
            pixels.append(contentsOf:[Float(v/g.x),Float(v/g.y),Float(v/g.z),1])
        }}
        let image = CIImage(bitmapData:pixels.withUnsafeBytes { Data($0) }, bytesPerRow:48*16,
                            size:CGSize(width:48,height:36), format:.RGBAf, colorSpace:PanoramaEngine.linearSpace)
        let raster = PanoramaRaster(image:image,context:PanoramaEngine().context,width:48,height:36)
        // The same plate with a reliable interior fit should keep the more
        // precise existing solution instead of being re-fit to the short arc.
        let plate = try XCTUnwrap(LCCSinglePhotoScorer.solve(raster:raster, sensor:sensor, field:field,
            xRange:-25...25, yRange:-45...25, legacyOffset:truth, cancellation:.init()))
        XCTAssertTrue(plate.usesLegacy)
        XCTAssertEqual(plate.offsetMM,truth)
        XCTAssertTrue(plate.usesCutoffGeometry)
        let solution = try XCTUnwrap(LCCSinglePhotoScorer.solve(raster:raster, sensor:sensor, field:field,
            xRange:-25...25, yRange:-45...25, legacyOffset:.zero, cancellation:.init()))
        XCTAssertEqual(solution.offsetMM.x,truth.x,accuracy:2)
        XCTAssertEqual(solution.offsetMM.y,truth.y,accuracy:2)
        let offsets = try XCTUnwrap(solution.weightedOffsets)
        XCTAssertTrue(LCCWeightedOffset.valid(offsets))
        XCTAssertEqual(offsets.first?.usesCutoffGeometry,true)
        let decoded = try JSONDecoder().decode([LCCWeightedOffset].self, from:JSONEncoder().encode(offsets))
        let automatic = LCCFrameGainField(field:field,offsets:decoded)
        let manual = LCCFrameGainField(field:field,offsets:[.init(offsetMM:solution.offsetMM,weight:1)])
        let corner = CGPoint(x:-21,y:16)
        XCTAssertGreaterThan(try XCTUnwrap(manual.gain(at:corner)).y,64)
        XCTAssertEqual(offsets.count,1)
        XCTAssertEqual(offsets[0].weight,1)
        for y in 0..<36 { for x in 0..<48 {
            let p = CGPoint(x:((Double(x)+0.5)/48-0.5)*sensor.width,
                            y:(0.5-(Double(y)+0.5)/36)*sensor.height)
            XCTAssertEqual(automatic.gain(at:p),manual.gain(at:p))
            XCTAssertEqual(automatic.cameraGain(at:p),manual.cameraGain(at:p))
        }}
        let near = CGPoint(x:18,y:-12)
        XCTAssertEqual(automatic.cameraGain(at:near),manual.cameraGain(at:near))
        XCTAssertEqual(automatic.gain(at:near),manual.gain(at:near))
    }
}
