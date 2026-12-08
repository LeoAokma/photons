import CoreImage
import XCTest
@testable import PhotonsPanorama

final class LCCLegacySensorGeometryTests: XCTestCase {
    func testLegacyCatalogAndPayloadAgreeAndMeasurementsSurvive() throws {
        var profile = LCCProfileTests().sample()
        profile.sensorGeometryVersion = nil
        profile.camera = "Phase One IQ160"
        var frame = profile.captures[0]
        frame.sensorWidth = 54
        frame.sensorHeight = 40
        frame.shiftX = 12
        frame.shiftY = -5
        frame.renderGrid = frame.grid
        frame.grid.channels = ["R", "G1", "B", "G2"]
        frame.grid.space = "camera-cfa-normalized-v2"
        frame.grid.x = [-26, 26]
        frame.grid.values = LCCMeasurementGrid.pack((0..<16).map { Float($0) / 16 })
        frame.grid.standardError = frame.grid.values
        var portrait = frame
        portrait.id = UUID()
        portrait.orientation = .portraitRight
        portrait.sensorWidth = 40
        portrait.sensorHeight = 54
        portrait.grid.x = [-19, 19]
        profile.captures = [frame, portrait]
        profile.measuredOverlapSelections = [.init(signature: Data(), plates: [])]

        let original = try LCCProfileCodec.encode(profile)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try original.write(to: url)
        let restored = try LCCProfileCodec.decode(original)
        try restored.validate()
        let summary = try LCCProfileCodec.summary(at: url)
        XCTAssertEqual(summary, LCCProfileSummary(restored))
        XCTAssertEqual(restored.id, profile.id)
        XCTAssertNil(restored.measuredOverlapSelections)
        for (before, after) in zip(profile.captures, restored.captures) {
            let w = before.orientation.isPortrait ? 40.4 : 53.9
            let h = before.orientation.isPortrait ? 53.9 : 40.4
            XCTAssertEqual(after.sensorWidth, w)
            XCTAssertEqual(after.sensorHeight, h)
            let xScale = w / before.sensorWidth, yScale = h / before.sensorHeight
            XCTAssertEqual(after.grid.x, before.grid.x.map { $0 * xScale })
            XCTAssertEqual(after.grid.y, before.grid.y.map { $0 * yScale })
            XCTAssertEqual(after.renderGrid?.x, before.renderGrid?.x.map { $0 * xScale })
            XCTAssertEqual(after.renderGrid?.y, before.renderGrid?.y.map { $0 * yScale })
            XCTAssertEqual(after.grid.values, before.grid.values)
            XCTAssertEqual(after.renderGrid?.values, before.renderGrid?.values)
            XCTAssertEqual(after.grid.standardError, before.grid.standardError)
            XCTAssertEqual(after.shiftX, before.shiftX)
            XCTAssertEqual(after.shiftY, before.shiftY)
            XCTAssertEqual(after.id, before.id)
        }
        XCTAssertEqual(try LCCProfileCodec.decode(LCCProfileCodec.encode(restored)), restored)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testNewCustomDimensionsAndUnidentifiedLegacyBackArePreserved() throws {
        var profile = LCCProfileTests().sample()
        profile.camera = "IQ4 150MP"
        profile.captures[0].sensorWidth = 54
        profile.captures[0].sensorHeight = 40
        XCTAssertEqual(try LCCProfileCodec.decode(LCCProfileCodec.encode(profile)), profile)
        profile.sensorGeometryVersion = nil
        profile.camera = "Other 5440 back"
        XCTAssertEqual(try LCCProfileCodec.decode(LCCProfileCodec.encode(profile)), profile)
        profile.camera = "IQ4 150MP"
        profile.captures[0].sensorWidth = 53.8
        let custom = try LCCProfileCodec.decode(LCCProfileCodec.encode(profile))
        XCTAssertEqual(custom.captures, profile.captures)
    }

    func testOnlyAnExplicitOldPanoramaPresetChangesTheNativeFootprint() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).tif")
        defer { try? FileManager.default.removeItem(at: url) }
        try CIContext().writeTIFFRepresentation(of: CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32)),
            to: url, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let source = try PanoramaSource(url: url)
        let old = SensorSize(width: 40, height: 54, source: "手动：54 × 40（按实际后背尺寸）")
        var manifest = PanoramaManifest(rendered: source, sensor: old, footprint: CGSize(width: 90, height: 80),
                                       orientation: .degrees90, body: .alpa12Plus)
        manifest.frames[0].camera = "IQ4 150MP"
        let read = try XCTUnwrap(PanoramaManifest.read(from: manifest.metadata()))
        XCTAssertEqual(read.frames[0].sensor?.width, 40)
        XCTAssertEqual(read.frames[0].sensor?.height, 53.4)
        XCTAssertEqual(try XCTUnwrap(read.frames[0].nativeFootprintMM).width, 90 * 53.4 / 54, accuracy: 1e-10)
        manifest.frames[0].sensor?.source = "Manual"
        let custom = try XCTUnwrap(PanoramaManifest.read(from: manifest.metadata()))
        XCTAssertEqual(custom.frames[0].sensor, manifest.frames[0].sensor)
        XCTAssertEqual(custom.frames[0].nativeFootprintMM, manifest.frames[0].nativeFootprintMM)
    }

    func testIQ4UserProfileAndSceneInputs() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_IQ4_SENSOR_FIXTURES"] else {
            throw XCTSkip("Set PHOTONS_IQ4_SENSOR_FIXTURES to the IQ4 white plate and its exported inputs")
        }
        let directory = URL(fileURLWithPath: path)
        let url = directory.appendingPathComponent("APO-digitar 43XL 5440.photonslcc")
        let profile = try LCCProfileCodec.decode(Data(contentsOf: url))
        try profile.validate()
        XCTAssertEqual(profile.captures.count, 44)
        let summary = try LCCProfileCodec.summary(at: url)
        XCTAssertEqual(summary, LCCProfileSummary(profile))
        for name in ["P0007775.IIQ", "P0007775-full-bayer.dng", "P0007775-half-bayer.dng",
                     "P0007775-C1-full-16bit.tif", "P0007775-C1-half-16bit.tif"] {
            let scene = try PanoramaSource(url: directory.appendingPathComponent(name))
            XCTAssertEqual(scene.sensor?.width, 53.4, name)
            XCTAssertEqual(scene.sensor?.height, 40, name)
            XCTAssertNotNil(summary.match(camera: scene.camera, exifOrientation: scene.orientation, sensor: scene.sensor), name)
            if scene.url.pathExtension.lowercased() == "tif" {
                var format = LCCSensorFormat()
                format.configure(for: scene, embedded: nil)
                let manifest = try XCTUnwrap(format.geometry(source: scene, embedded: nil, body: .alpa12Plus, orientation: .degrees0))
                XCTAssertNil(manifest.frames.first?.nativeFootprintMM)
                let result = try LCCCorrectionEngine.postProcess(scene: scene, manifest: manifest, profile: profile)
                try LCCCorrectionEngine.validatePreview(result.plan)
                XCTAssertEqual(result.plan.lccState?.coveredFraction, 1)
                XCTAssertEqual(result.manifest.correctionMethod, "rendered-rgb-post-correction")
                XCTAssertEqual(result.plan.outputSize, scene.size)
            } else {
                let result = try LCCCorrectionEngine.single(scene: scene, profile: profile, refine: false, body: .alpa12Plus)
                XCTAssertEqual(result.plan.lccState?.coveredFraction, 1, name)
                try LCCCorrectionEngine.validatePreview(result.plan)
            }
        }
    }
}
