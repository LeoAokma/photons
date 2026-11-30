import XCTest
import CoreImage
import PhotonsPanorama

final class LCCSensorFormatTests: XCTestCase {
    let landscape = CGSize(width: 900, height: 600)
    let portrait = CGSize(width: 600, height: 900)

    func testNativeCompositeUsesPixelPitchAndRetainsCalibrationBack() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("pano-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at:url) }
        try CIContext().writeTIFFRepresentation(of:CIImage(color:.gray).cropped(to:CGRect(x:0,y:0,width:600,height:330)),
            to:url,format:.RGBA16,colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!)
        let source=try PanoramaSource(url:url)
        var format=LCCSensorFormat()
        format.configure(for:source,embedded:nil)
        XCTAssertTrue(format.nativePanorama); XCTAssertTrue(format.needsGeometry(source:source,embedded:nil))
        format.choice = .custom; format.width=44; format.height=33; format.sensorLongEdgePixels=440
        let geometry=try XCTUnwrap(format.geometry(source:source,embedded:nil,body:.alpa12XY,orientation:.degrees0))
        XCTAssertEqual(geometry.visiblePhysicalSize,CGSize(width:60,height:33))
        XCTAssertEqual(geometry.frames[0].sensor?.width,44)
        XCTAssertEqual(geometry.physicalPoint(u:1,v:1),CGPoint(x:30,y:-16.5))
        try geometry.validate()
        let decoded=try JSONDecoder().decode(PanoramaManifest.self,from:geometry.encoded())
        XCTAssertEqual(decoded.visiblePhysicalSize,geometry.visiblePhysicalSize)
        format.sensorLongEdgePixels=0
        XCTAssertTrue(format.needsGeometry(source:source,embedded:nil))
    }

    func testPhotonsStitchUsesRecordedCanvasRegardlessOfExportPixelSize() throws {
        guard let path=ProcessInfo.processInfo.environment["PHOTONS_GEOMETRY_PANO"] else {throw XCTSkip("External stitched photo")}
        let url=URL(fileURLWithPath:path), source=try PanoramaSource(url:url)
        let embedded=try XCTUnwrap(PanoramaManifest.read(from:url))
        var format=LCCSensorFormat(); format.configure(for:source,embedded:embedded)
        XCTAssertFalse(format.nativePanorama)
        let geometry=try XCTUnwrap(format.geometry(source:source,embedded:embedded,body:.alpa12Max,orientation:.degrees0))
        let size=try XCTUnwrap(geometry.visiblePhysicalSize), back=try XCTUnwrap(geometry.frames.first?.sensor)
        XCTAssertGreaterThan(size.width,back.width); XCTAssertGreaterThan(size.height,back.height)
        print("Native stitch geometry",source.size,"physical mm",size,"original sensor",back.width,back.height)
    }

    func testAutomaticAndPresetGeometry() throws {
        var format = LCCSensorFormat()
        let recorded = SensorSize(width: 33, height: 44, source: "EXIF")
        XCTAssertEqual(format.sensor(recorded: recorded, pixels: portrait)?.width, 33)
        XCTAssertNil(format.sensor(recorded: nil, pixels: landscape))
        for (choice, width, height) in [(LCCSensorFormat.Choice.medium44, 43.8, 32.9), (.medium54, 54, 40), (.fullFrame, 36, 24)] {
            format.choice = choice
            XCTAssertEqual(format.sensor(recorded: recorded, pixels: landscape)?.width, width)
            XCTAssertEqual(format.sensor(recorded: nil, pixels: portrait)?.width, height)
        }
    }

    func testCustomGeometryAndInvalidInput() {
        var format = LCCSensorFormat()
        format.choice = .custom
        format.width = 48
        format.height = 36
        XCTAssertEqual(format.sensor(recorded: nil, pixels: portrait)?.height, 48)
        for invalid in [0, -1, .nan, .infinity, 100] {
            format.width = invalid
            XCTAssertFalse(format.valid)
            XCTAssertNil(format.sensor(recorded: nil, pixels: landscape))
        }
    }
}
