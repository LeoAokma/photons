import CoreImage
import XCTest
@testable import PhotonsPanorama
@testable import PhotonsUI

@MainActor
final class StandaloneLCCPreviewTests: XCTestCase {
    func waitUntilIdle(_ model: LCCWindowModel) async throws {
        let deadline = Date().addingTimeInterval(90)
        while model.busy, Date() < deadline { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.error)
    }

    func testRealAutomaticPreviewSurvivesTabChangesAndShowsDifferentPixels() async throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_STANDALONE_LCC_RAW"] else {
            throw XCTSkip("Set PHOTONS_STANDALONE_LCC_RAW to a compatible 43XL + IIIc RAW")
        }
        let source = try PanoramaSource(url: URL(fileURLWithPath: path))
        let model = LCCWindowModel(urls: [source.url])
        model.scenes = [source]
        model.loadProfilePreview()
        try await waitUntilIdle(model)
        let before = try XCTUnwrap(model.displayedPlan?.preview)
        model.correct(traditional: false)
        try await waitUntilIdle(model)
        let corrected = try XCTUnwrap(model.displayedPlan?.preview)
        let manifest = try XCTUnwrap(model.correctedManifest)
        XCTAssertTrue(manifest.correctionApplied)
        XCTAssertEqual(manifest.profileOffsetMM, model.resolvedOffset)
        let originalSamples = samples(before), correctedSamples = samples(corrected)
        XCTAssertGreaterThan(zip(originalSamples, correctedSamples).map { abs($0 - $1) }.max() ?? 0, 0.01)
        model.showingOriginal = true
        XCTAssertTrue(model.displayedPlan?.preview === before)
        model.loadProfilePreview()
        XCTAssertFalse(model.busy)
        model.showingOriginal = false
        XCTAssertTrue(model.displayedPlan?.preview === corrected)
        model.sensorFormat.choice = .fullFrame
        XCTAssertNil(model.correctedManifest)
        XCTAssertTrue(model.displayedPlan?.preview === before)
    }

    private func samples(_ image: CGImage) -> [Float] {
        let ci = CIImage(cgImage: image)
        let reduced = ci.transformed(by: CGAffineTransform(scaleX: 16 / ci.extent.width, y: 16 / ci.extent.height))
        var data = [Float](repeating: 0, count: 16 * 16 * 4)
        CIContext().render(reduced, toBitmap: &data, rowBytes: 16 * 16,
            bounds: CGRect(x: 0, y: 0, width: 16, height: 16), format: .RGBAf,
            colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
        return data
    }
}
