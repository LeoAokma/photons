import XCTest
@testable import PhotonsPanorama

final class LCCNativeStopTests: XCTestCase {
    func testNativeSpanAtMechanicalStops() throws {
        func constraint(_ extraWidth: Double, body: PanoramaCameraBody = .alpa12Max,
                        orientation: PanoramaBodyOrientation = .degrees0) throws -> LCCTravelConstraint {
            try LCCTravelConstraint(centers: [.zero], body: body, orientation: orientation, calibration: nil,
                                    extraHalfSpans: [CGSize(width: extraWidth / 2, height: 0)])
        }
        XCTAssertEqual(try constraint(35).horizontal, -0.5...0.5)
        XCTAssertEqual(try constraint(36.19).horizontal, 0...0)
        XCTAssertEqual(try constraint(36.6).horizontal, 0...0)
        XCTAssertThrowsError(try constraint(36.601))
        XCTAssertGreaterThan(try constraint(36.601, body: .alpa12XY).horizontal.upperBound, 0)
        XCTAssertThrowsError(try constraint(0.19, body: .alpa12STC, orientation: .degrees90))
        let oneWay = PanoramaCameraBody.custom(try CameraBodyProfile(name: "One way", travel: .init(left: 0, right: 12, up: 3, down: 0)))
        XCTAssertEqual(try constraint(12.3, body: oneWay).horizontal.lowerBound, -6.15, accuracy: 1e-9)
        XCTAssertThrowsError(try constraint(12.301, body: oneWay))
        XCTAssertThrowsError(try constraint(.nan))
    }

    func testBoston613NativeFootprintFitsSelectedBody() throws {
        let (source, manifest, profile) = try boston613()
        let size = try XCTUnwrap(manifest.visiblePhysicalSize)
        print("0613 native", source.size, "mm", size, "profile", profile.name)
        XCTAssertEqual(size.width, 79.99, accuracy: 0.02)
        let (placed, travel) = try LCCCorrectionEngine.postPlacement(manifest, profile: profile, body: .alpa12Max)
        XCTAssertEqual(travel.horizontal, 0...0)
        XCTAssertEqual(placed.visiblePhysicalSize, size)
        XCTAssertEqual(placed.canvas, source.size)
    }

    private func boston613() throws -> (PanoramaSource, PanoramaManifest, LCCLensProfile) {
        guard let folder = ProcessInfo.processInfo.environment["PHOTONS_BOSTON_DIR"] else {
            throw XCTSkip("Requires the native-resolution B0000613-Pano.dng")
        }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("B0000613-Pano.dng")
        let source = try PanoramaSource(url: url)
        let embedded = try PanoramaManifest.read(from: url)
        var format = LCCSensorFormat()
        format.configure(for: source, embedded: embedded)
        let manifest = try XCTUnwrap(format.geometry(source: source, embedded: embedded, body: .alpa12Max, orientation: .degrees0))
        let profileURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Sources/PhotonsPanorama/Profiles/120n-cfv100c.photonslcc")
        return (source, manifest, try LCCProfileCodec.decode(Data(contentsOf: profileURL)))
    }
}
