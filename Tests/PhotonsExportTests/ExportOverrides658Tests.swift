import XCTest
import PhotonsCore
@testable import PhotonsExport

/// 658 — per-invocation overrides applied by `photonsctl export batch`.
final class ExportOverrides658Tests: XCTestCase {

    func testEmptyOverridesLeavePresetUntouched() {
        let base = ExportPreset(format: .jpeg, quality: 0.85)
        var preset = base
        let overrides = ExportOverrides()
        XCTAssertTrue(overrides.isEmpty)
        overrides.apply(to: &preset)
        XCTAssertEqual(preset, base)
    }

    func testPartialOverrideTouchesOnlyPresentFields() {
        // Amount only: radius/masking/resampling stay at their defaults.
        var preset = ExportPreset(format: .jpeg, quality: 0.85)
        ExportOverrides(sharpeningAmount: 80).apply(to: &preset)
        XCTAssertEqual(preset.outputSharpening.amount, 80)
        XCTAssertEqual(preset.outputSharpening.radius, 1.0)
        XCTAssertEqual(preset.outputSharpening.masking, 0)
        XCTAssertEqual(preset.resampling, .area)

        // Resampling only: sharpening untouched.
        var preset2 = ExportPreset(format: .jpeg, quality: 0.85)
        ExportOverrides(resampling: .lanczos3).apply(to: &preset2)
        XCTAssertEqual(preset2.outputSharpening, .identity)
        XCTAssertEqual(preset2.resampling, .lanczos3)
    }

    func testClampingAndNonFinite() {
        var preset = ExportPreset(format: .jpeg, quality: 0.85)

        var o = ExportOverrides(sharpeningAmount: 999, sharpeningRadius: 0.1, sharpeningMasking: 200)
        o.apply(to: &preset)
        XCTAssertEqual(preset.outputSharpening.amount, 150)
        XCTAssertEqual(preset.outputSharpening.radius, 0.5)
        XCTAssertEqual(preset.outputSharpening.masking, 100)

        o = ExportOverrides(sharpeningAmount: -5, sharpeningRadius: 9, sharpeningMasking: -3)
        o.apply(to: &preset)
        XCTAssertEqual(preset.outputSharpening.amount, 0)
        XCTAssertEqual(preset.outputSharpening.radius, 3.0)
        XCTAssertEqual(preset.outputSharpening.masking, 0)

        // Chosen policy for non-finite input: ignore that field (keep its previous value).
        var p = ExportPreset(format: .jpeg, quality: 0.85,
                             outputSharpening: OutputSharpening(amount: 42, radius: 1.25, masking: 10))
        ExportOverrides(sharpeningAmount: .nan, sharpeningRadius: .infinity,
                        sharpeningMasking: -.infinity).apply(to: &p)
        XCTAssertEqual(p.outputSharpening, OutputSharpening(amount: 42, radius: 1.25, masking: 10))
    }

    func testAllFieldsAndPresetEncoding() throws {
        var preset = ExportPreset(format: .jpeg, quality: 0.85)
        ExportOverrides(sharpeningAmount: 80, sharpeningRadius: 1.5,
                        sharpeningMasking: 30, resampling: .lanczos3).apply(to: &preset)
        XCTAssertEqual(preset.outputSharpening, OutputSharpening(amount: 80, radius: 1.5, masking: 30))
        XCTAssertEqual(preset.resampling, .lanczos3)
        let json = String(decoding: try preset.data(), as: UTF8.self)
        XCTAssertTrue(json.contains("outputSharpening"))
        XCTAssertTrue(json.contains("resampling"))
    }
}
