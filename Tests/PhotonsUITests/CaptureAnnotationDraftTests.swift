import XCTest
import PhotonsCatalog
@testable import PhotonsWorkspaceUI

final class CaptureAnnotationDraftTests: XCTestCase {
    func testPartialLocalizedReadingsPreserveZeroAndUnknowns() throws {
        var record = CaptureAnnotation(assetID: "sample")
        record.swingDegrees = -1.25
        var draft = CaptureAnnotationDraft(record, locale: Locale(identifier: "fr_FR"))
        XCTAssertEqual(draft.text[.swing], "-1,25")
        XCTAssertEqual(draft.applying(.swing, to: record), record)
        draft.text[.shiftX] = "0"
        draft.text[.shiftY] = " −17,5 "
        draft.text[.swing] = ""
        var saved = record
        for reading in CaptureReading.allCases {
            saved = try XCTUnwrap(draft.applying(reading, to: saved))
        }
        XCTAssertEqual(saved.shiftXMM, 0)
        XCTAssertEqual(saved.shiftYMM, -17.5)
        XCTAssertNil(saved.tiltDegrees)
        XCTAssertNil(saved.swingDegrees)
    }

    func testInvalidEditsCannotEraseAnExistingReading() {
        var record = CaptureAnnotation(assetID: "sample")
        record.tiltDegrees = 5
        var draft = CaptureAnnotationDraft(record, locale: Locale(identifier: "en_US"))
        for invalid in ["-", "NaN", "+inf", "1.2.3", "five", "1e999"] {
            draft.text[.tilt] = invalid
            XCTAssertNil(draft.applying(.tilt, to: record))
            XCTAssertEqual(draft.record, record)
        }
        draft.text[.tilt] = "+0.25"
        XCTAssertEqual(draft.applying(.tilt, to: record)?.tiltDegrees, 0.25)
    }
}
