import XCTest
import CoreImage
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

    func testProfileFitHonorsPhysicalAndPercentageLimitsAndHoles() {
        func scale(width: Double, rects: [CGRect], center: CGPoint = .zero) -> Double {
            LCCProfileFootprint.scale(for: [.init(center: center, size: CGSize(width: width, height: 20),
                region: LCCCoverageRegion(rects))], offset: .zero)
        }
        let full = [CGRect(x: -40, y: -15, width: 80, height: 30)]
        XCTAssertEqual(scale(width: 80, rects: full), 1)
        XCTAssertEqual(scale(width: 80.192, rects: full), 80.192 / 80, accuracy: 1e-8)
        XCTAssertEqual(scale(width: 80.6, rects: full), 80.6 / 80, accuracy: 1e-8)
        XCTAssertEqual(scale(width: 80.602, rects: full), 1)
        XCTAssertEqual(scale(width: 80, rects: full, center: CGPoint(x: 0.25, y: 0)), 40.25 / 40, accuracy: 1e-8)
        let small = [CGRect(x: -10, y: -15, width: 20, height: 30)]
        XCTAssertEqual(scale(width: 20.2, rects: small), 1.01, accuracy: 1e-8)
        XCTAssertEqual(scale(width: 20.21, rects: small), 1)
        let offAxis = [CGRect(x: 10.02, y: -15, width: 29.98, height: 30)]
        // Only a narrow interval fits. Trying just the largest allowed scale would miss it.
        XCTAssertEqual(scale(width: 30.05, rects: offAxis, center: CGPoint(x: 25.075, y: 0)), 40.1 / 40, accuracy: 1e-8)
        let gap = [CGRect(x: -40, y: -15, width: 39.95, height: 30), CGRect(x: 0.05, y: -15, width: 39.95, height: 30)]
        XCTAssertEqual(scale(width: 80.19, rects: gap), 1)
    }

    func testBoston613AutomaticCorrectionAndRenderedPixels() throws {
        let (source, manifest, profile) = try boston613()
        let result = try LCCCorrectionEngine.postProcess(scene: source, manifest: manifest, profile: profile)
        let state = try XCTUnwrap(result.plan.lccState)
        XCTAssertTrue(state.complete)
        XCTAssertEqual(state.coveredFraction, 1)
        XCTAssertNil(state.profileScale, "The real 120N calibration already covers the image")
        XCTAssertEqual(result.plan.outputSize, source.size)
        XCTAssertEqual(result.manifest.visiblePhysicalSize, manifest.visiblePhysicalSize)
        XCTAssertTrue(result.manifest.correctionApplied)
        let engine = PanoramaEngine()
        let original = try engine.singlePhoto(source)
        let before = PanoramaRaster(image: original.previewImages[0], context: engine.context, width: 80, height: 52)
        let after = PanoramaRaster(image: result.plan.previewImages[0], context: engine.context, width: 80, height: 52)
        let difference = zip(before.rgba, after.rgba).map { abs($0 - $1) }.max() ?? 0
        XCTAssertGreaterThan(difference, 0.001)
        print("0613 corrected", "optical offset", state.offsetMM, "coverage", state.coveredFraction, "scale", state.profileScale ?? 1, "max sample change", difference)
        let userCenter = CGPoint(x: 0, y: 7.21)
        let manualOffset = try XCTUnwrap(manifest.offset(pictureCenter: userCenter))
        let manual = try LCCCorrectionEngine.postProcess(scene: source, manifest: manifest, profile: profile, offset: manualOffset)
        XCTAssertEqual(manual.manifest.pictureCenter(offset: try XCTUnwrap(manual.manifest.profileOffsetMM)), userCenter)
        XCTAssertTrue(try XCTUnwrap(manual.plan.lccState).complete)
        XCTAssertNil(manual.manifest.profileScale)
        if let folder = ProcessInfo.processInfo.environment["PHOTONS_0613_PREVIEWS"] {
            let output = URL(fileURLWithPath: folder)
            let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            for (name, plan) in [("0613-before", original), ("0613-120N-auto", result.plan), ("0613-120N-center-7.21mm", manual.plan)] {
                let preview = try XCTUnwrap(plan.preview)
                try engine.context.writeJPEGRepresentation(of: CIImage(cgImage: preview), to: output.appendingPathComponent(name + ".jpg"), colorSpace: colorSpace)
            }
        }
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
