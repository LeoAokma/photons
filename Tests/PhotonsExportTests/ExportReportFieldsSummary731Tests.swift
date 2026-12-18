import XCTest
import PhotonsLocalization
@testable import PhotonsExport

/// 731 — `ExportPreset.reportFields` carries `summary` alongside the existing keys, same value as
/// `ExportPreset.summary`.
final class ExportReportFieldsSummary731Tests: XCTestCase {

    func testDefaultReportFieldsCarrySummary() {
        let p = ExportPreset(format: .jpeg)
        let d = p.reportFields

        XCTAssertEqual(d["summary"] as? String, p.summary)

        // 696 — old keys stay.
        XCTAssertEqual(d["format"] as? String, p.format.rawValue)
        XCTAssertEqual(d["longEdge"] as? Int, 0)
        XCTAssertEqual(d["quality"] as? Double, p.quality)
        XCTAssertEqual(d["bitDepth"] as? Int, p.effectiveBitDepth)
        XCTAssertEqual(d["colorSpace"] as? String, p.colorSpace.rawValue)
        XCTAssertEqual(d["hdr"] as? String, "")
        XCTAssertEqual(d["writeXMP"] as? Bool, p.writeXMP)
        XCTAssertEqual(d["nameTemplate"] as? String, p.nameTemplate)
        XCTAssertEqual(d["resampling"] as? String, ExportResampling.area.rawValue)
        XCTAssertEqual(d["sharpenAmount"] as? Double, OutputSharpening.identity.amount)
        XCTAssertEqual(d["sharpenRadius"] as? Double, OutputSharpening.identity.radius)
        XCTAssertEqual(d["sharpenMasking"] as? Double, OutputSharpening.identity.masking)
    }

    func testCustomSummaryReflectsResamplingAndSharpening() {
        var p = ExportPreset(format: .jpeg)
        p.resampling = .lanczos3
        p.outputSharpening = OutputSharpening(amount: 80, radius: 1.0, masking: 0)

        let d = p.reportFields
        let summary = d["summary"] as? String

        XCTAssertEqual(summary, p.summary)
        XCTAssertTrue(summary?.contains(ExportResampling.lanczos3.displayName) == true)
        XCTAssertTrue(summary?.contains(Loc.t("锐化 {0}%", String(describing: 80))) == true)
    }
}
