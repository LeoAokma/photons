import XCTest
import PhotonsCore
@testable import PhotonsExport

/// 696 — `ExportPreset.reportFields`: flat `preset` block of `photonsctl export batch --json`,
/// keeping the old keys and adding resampling / output sharpening.
final class ExportReportFields696Tests: XCTestCase {

    func testDefaultReportFieldsKeepOldKeys() {
        let preset = ExportPreset(format: .jpeg)
        let d = preset.reportFields

        XCTAssertEqual(d["format"] as? String, preset.format.rawValue)
        XCTAssertEqual(d["longEdge"] as? Int, 0)
        XCTAssertEqual(d["quality"] as? Double, preset.quality)
        XCTAssertEqual(d["bitDepth"] as? Int, preset.effectiveBitDepth)
        XCTAssertEqual(d["colorSpace"] as? String, preset.colorSpace.rawValue)
        XCTAssertEqual(d["hdr"] as? String, "")
        XCTAssertEqual(d["writeXMP"] as? Bool, preset.writeXMP)
        XCTAssertEqual(d["nameTemplate"] as? String, preset.nameTemplate)

        XCTAssertEqual(d["resampling"] as? String, ExportResampling.area.rawValue)
        XCTAssertEqual(d["sharpenAmount"] as? Double, OutputSharpening.identity.amount)
        XCTAssertEqual(d["sharpenRadius"] as? Double, OutputSharpening.identity.radius)
        XCTAssertEqual(d["sharpenMasking"] as? Double, OutputSharpening.identity.masking)
    }

    func testCustomReportFields() {
        var preset = ExportPreset(format: .jpeg)
        preset.resampling = .lanczos3
        preset.outputSharpening = OutputSharpening(amount: 80, radius: 1.5, masking: 25)

        let d = preset.reportFields

        XCTAssertEqual(d["resampling"] as? String, ExportResampling.lanczos3.rawValue)
        XCTAssertEqual(d["sharpenAmount"] as? Double, 80)
        XCTAssertEqual(d["sharpenRadius"] as? Double, 1.5)
        XCTAssertEqual(d["sharpenMasking"] as? Double, 25)
        XCTAssertEqual(d["format"] as? String, preset.format.rawValue)
        XCTAssertEqual(d["longEdge"] as? Int, 0)
        XCTAssertEqual(d["quality"] as? Double, preset.quality)
        XCTAssertEqual(d["bitDepth"] as? Int, preset.effectiveBitDepth)
        XCTAssertEqual(d["colorSpace"] as? String, preset.colorSpace.rawValue)
        XCTAssertEqual(d["hdr"] as? String, "")
        XCTAssertEqual(d["writeXMP"] as? Bool, preset.writeXMP)
        XCTAssertEqual(d["nameTemplate"] as? String, preset.nameTemplate)
    }
}
