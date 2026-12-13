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
        let token = PanoramaCancellation()
        token.cancel()
        XCTAssertThrowsError(try LCCOcclusionGeometry.measuredCircle(field:field,cancellation:token))
    }
}
