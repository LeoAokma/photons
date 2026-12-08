import AppKit
import CoreImage
import XCTest
@testable import PhotonsPanorama
@testable import PhotonsUI
import PhotonsWorkspaceUI

@MainActor
final class StandaloneLCCPreviewTests: XCTestCase {
    func waitUntilIdle(_ model: LCCWindowModel) async throws {
        let deadline = Date().addingTimeInterval(90)
        while model.busy, Date() < deadline { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.error)
    }

    func testBorrowingCFVProfileRequiresContinueBeforeIQ4Preview() async throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_IQ4_SENSOR_FIXTURES"] else {
            throw XCTSkip("Set PHOTONS_IQ4_SENSOR_FIXTURES to the IQ4 test folder")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LCCProfileStore(directory: root)
        try store.installBundledProfile()
        let url = URL(fileURLWithPath: path).appendingPathComponent("P0007775-full-bayer.dng")
        let scene = try PanoramaSource(url: url)
        let model = LCCWindowModel(urls: [url], profileStore: store)
        model.scenes = [scene]
        model.positionConfirmed = true
        model.refine = false
        model.correct(traditional: false)
        XCTAssertTrue(model.backReview.isPresented)
        XCTAssertFalse(model.busy)
        model.backReview.respond(continueCorrection: false)
        XCTAssertNil(model.correctedManifest)
        XCTAssertFalse(model.busy)
        model.correct(traditional: false)
        XCTAssertTrue(model.backReview.isPresented)
        model.backReview.respond(continueCorrection: true)
        try await waitUntilIdle(model)
        let corrected = try XCTUnwrap(model.profilePreview?.lccState)
        XCTAssertEqual(corrected.profileID, LCCLensProfile.builtInID)
        XCTAssertEqual(corrected.sensor.width, 53.4)
        XCTAssertEqual(corrected.coveredFraction, 1)
        XCTAssertNil(try store.load(corrected.profileID).backConfirmation)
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
        let plan = try XCTUnwrap(model.profilePreview)
        XCTAssertTrue(manifest.correctionApplied)
        if let candidates = plan.lccState?.weightedOffsets {
            XCTAssertTrue(model.hasBlendedPosition)
            XCTAssertEqual(manifest.weightedOffsets, candidates)
            XCTAssertNil(manifest.profileOffsetMM)
            XCTAssertTrue(manifest.frames.allSatisfy { $0.shiftMM == nil })
            XCTAssertEqual(model.resolvedOffset, plan.lccState?.offsetMM)
            XCTAssertTrue(CapturePositionWriteback.positions(plan:plan,manifest:manifest,standalone:true).isEmpty)
        } else {
            XCTAssertFalse(model.hasBlendedPosition)
            XCTAssertEqual(manifest.profileOffsetMM, model.resolvedOffset)
        }
        let originalSamples = samples(before), correctedSamples = samples(corrected)
        XCTAssertGreaterThan(zip(originalSamples, correctedSamples).map { abs($0 - $1) }.max() ?? 0, 0.01)
        model.showingOriginal = true
        XCTAssertTrue(model.displayedPlan?.preview === before)
        model.loadProfilePreview()
        XCTAssertFalse(model.busy)
        model.showingOriginal = false
        XCTAssertTrue(model.displayedPlan?.preview === corrected)
        if model.hasBlendedPosition {
            model.setPositionConfirmed(true)
            XCTAssertNil(model.correctedManifest)
            XCTAssertTrue(model.displayedPlan?.preview === before)
            XCTAssertFalse(model.refine)
            XCTAssertEqual(model.shiftX, model.shiftX.rounded())
            XCTAssertEqual(model.shiftY, model.shiftY.rounded())
            model.correct(traditional:false)
            try await waitUntilIdle(model)
            let confirmed = try XCTUnwrap(model.correctedManifest)
            let confirmedPlan = try XCTUnwrap(model.profilePreview)
            XCTAssertNil(confirmed.weightedOffsets)
            XCTAssertEqual(confirmed.profileOffsetMM, model.resolvedOffset)
            XCTAssertEqual(CapturePositionWriteback.positions(plan:confirmedPlan,manifest:confirmed,standalone:true).count, 1)
        }
        model.sensorFormat.choice = .fullFrame
        XCTAssertNil(model.correctedManifest)
        XCTAssertTrue(model.displayedPlan?.preview === before)
    }

    func testManualReviewAppliesOnlyTheLastRenderedPhysicalOffset() async throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_STANDALONE_LCC_RAW"] else {
            throw XCTSkip("Set PHOTONS_STANDALONE_LCC_RAW to a compatible 43XL + IIIc RAW")
        }
        _ = NSApplication.shared
        let source = try PanoramaSource(url: URL(fileURLWithPath:path))
        let model = LCCWindowModel(urls:[source.url])
        let parent = NSWindow(contentRect:NSRect(x:0,y:0,width:1100,height:750),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        parent.isReleasedWhenClosed=false; model.window=parent
        defer { model.cancelCorrection(); parent.close() }
        model.scenes=[source];model.loadProfilePreview()
        try await waitUntilIdle(model)
        model.alignManually()
        try await waitUntilIdle(model)
        let first=try XCTUnwrap(model.alignmentWindow)
        XCTAssertTrue(first.window?.sheetParent === parent)
        first.model.x=5
        first.close()
        XCTAssertNil(model.correctedManifest)
        model.alignManually()
        try await waitUntilIdle(model)
        let editor=try XCTUnwrap(model.alignmentWindow?.model)
        editor.x = -2; editor.y = -3
        let deadline=Date().addingTimeInterval(90)
        while editor.working,Date()<deadline { try await Task.sleep(for:.milliseconds(30)) }
        XCTAssertTrue(editor.canApply,editor.error ?? "")
        let initial=try XCTUnwrap(editor.preview.preview)
        editor.x = 2.75
        XCTAssertFalse(editor.canApply)
        while editor.working,Date()<deadline { try await Task.sleep(for:.milliseconds(30)) }
        let latest=try XCTUnwrap(editor.preview.preview)
        XCTAssertGreaterThan(zip(samples(initial),samples(latest)).map { abs($0-$1) }.max() ?? 0,0.005)
        editor.apply()
        XCTAssertNil(model.alignmentWindow)
        XCTAssertTrue(model.displayedPlan?.preview === latest)
        XCTAssertEqual(model.correctedManifest?.profileOffsetMM,CGPoint(x:2.75,y:-3))
        XCTAssertEqual(model.shiftX,-2.75,accuracy:1e-10)
        XCTAssertEqual(model.shiftY,3,accuracy:1e-10)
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
