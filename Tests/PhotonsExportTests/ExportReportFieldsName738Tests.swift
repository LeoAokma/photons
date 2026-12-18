import XCTest
@testable import PhotonsExport

/// 738 — `ExportPreset.reportFields` carries `name` (empty string for an unnamed preset),
/// keeping the existing keys.
final class ExportReportFieldsName738Tests: XCTestCase {

    func testUnnamedPresetHasEmptyName() {
        let p = ExportPreset(format: .jpeg)
        XCTAssertNil(p.name)
        let d = p.reportFields

        XCTAssertEqual(d["name"] as? String, "")

        // Old keys stay.
        XCTAssertEqual(d["summary"] as? String, p.summary)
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

    func testNamedPresetCarriesName() {
        let p = ExportPreset(name: "Web Hero", format: .jpeg)

        XCTAssertEqual(p.reportFields["name"] as? String, "Web Hero")
        XCTAssertEqual(p.reportFields["summary"] as? String, p.summary)
    }
}
