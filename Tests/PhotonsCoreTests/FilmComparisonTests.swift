import XCTest
import PhotonsCore

final class FilmComparisonTests: XCTestCase {
    func testOriginalMatchesFreshPhotoInEditedFrameWithoutChangingEdit() {
        let framing = GeometryGroup(
            crop: NormalizedRect(x: 0.12, y: 0.17, width: 0.68, height: 0.62),
            rotationDegrees: 4, flipHorizontal: true, quarterTurns: 1,
            perspectiveVertical: 30, perspectiveHorizontal: -20, cropSpace: .canvas,
            guideLines: [StoredGuideLine(ax: 0.1, ay: 0.2, bx: 0.15, by: 0.9, vertical: true)])
        var edit = EditModel(geometry: framing)
        edit.light = LightGroup(exposure: 1, contrast: 15, temperature: 4700, tint: 5,
                                blackOffset: 0.003)
        edit.film = FilmSettings(stock: .portra400, exposure: -1.5, mtf: true, grain: true)
        edit.calibration = CalibrationGroup(shadowTint: 15, redHue: 10, blueSat: -25)
        edit.curve.white = [CurvePoint(0, 0), CurvePoint(0.5, 0.6), CurvePoint(2, 2)]
        edit.color = ColorGroup(vibrance: 12, saturation: -5, blackAndWhite: true)
        edit.color.bands[1].hue = 12
        edit.colorGrading.shadows = GradeWheel(hue: 180, saturation: 30)
        edit.effects = EffectsGroup(vignetteAmount: -25, grain: 40, texture: 20, dehaze: 12)
        edit.sharpen = SharpenGroup(amount: 0)
        edit.optics = OpticsGroup(caRed: 1)
        edit.masks = [Mask(id: "sky", components: [MaskComponent()],
                           adjustments: LocalAdjustments(exposure: 1, saturation: -15))]
        edit.showMaskID = "sky"
        edit.healSpots = [HealSpot(id: "spot")]
        edit.linearDenoiseLuma = 0.5
        let snapshot = edit

        let original = edit.disregardingParameters
        var fresh = EditModel.neutral
        fresh.geometry = framing
        XCTAssertEqual(original, fresh)
        XCTAssertEqual(original.renderInputs.key, fresh.renderInputs.key)
        XCTAssertEqual(original.renderStages, fresh.renderStages)
        XCTAssertTrue(edit.renderStages.contains(.film))
        XCTAssertFalse(original.renderStages.contains(.film))
        XCTAssertEqual(original.calibration, .identity)
        XCTAssertEqual(original.sharpen, EditModel.neutral.sharpen)
        XCTAssertEqual(original.disregardingParameters, original)
        XCTAssertEqual(edit, snapshot)
    }

    func testOriginalResetsDevelopmentInputsAndKeepsDocumentMetadata() {
        var edit = EditModel(schemaVersion: 12, processVersion: 1)
        edit.forwardExtras = ["futureThing": .number(1)]
        edit.forwardCompatVersion = EditModel.currentSchemaVersion + 1
        edit.detail.sharpening = 35
        edit.detailSettings = DetailSettings(luminanceNR: 10, colorNR: 20, sharpness: 40)
        edit.light.temperature = 5600
        edit.decoderVersion = "9.dng"
        edit.decoderVersionPolicy = .v9
        edit.resolvedDecoderVersion = "9.dng"

        let original = edit.disregardingParameters
        XCTAssertEqual(original.decodeInputs, .asShot)
        XCTAssertEqual(original.detail, .identity)
        XCTAssertEqual(original.schemaVersion, edit.schemaVersion)
        XCTAssertEqual(original.processVersion, edit.processVersion)
        XCTAssertEqual(original.forwardExtras, edit.forwardExtras)
        XCTAssertEqual(original.forwardCompatVersion, edit.forwardCompatVersion)
        XCTAssertEqual(EditModel.neutral.disregardingParameters, .neutral)
    }
}
