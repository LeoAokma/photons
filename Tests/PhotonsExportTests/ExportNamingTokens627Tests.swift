import XCTest
import PhotonsCore
@testable import PhotonsExport

/// 627 — `{camera}`, `{localdate}` and `{time}` filename tokens. Local-time expectations are
/// derived from `TimeZone.current` at runtime so the suite is green in any timezone.
final class ExportNamingTokens627Tests: XCTestCase {

    private let utc = TimeZone(secondsFromGMT: 0)!

    private func date(_ string: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = utc
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: string)!
    }

    private func localStamp(_ date: Date, format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = format
        return f.string(from: date)
    }

    func testKnownTokensIncludesOldAndNewSeven() {
        XCTAssertEqual(ExportNaming.knownTokens,
                       ["name", "date", "seq", "rating", "camera", "localdate", "time"])
        XCTAssertEqual(ExportNaming.knownTokens.count, 7)
    }

    func testDateStaysUTCWhileLocalDateAndTimeFollowCurrentTimezone() {
        // 23:30 UTC — in most non-UTC zones the local date differs from the UTC date, which
        // makes unintentional UTC/local mixing visible.
        let fixed = date("2026-03-04 23:30:00")
        let item = ExportItem(id: "1", name: "L1030433", captureDate: fixed, rating: 4,
                              cameraKey: "leica|sl3")

        let utcDate = ExportNaming.baseName(template: "{date}", item: item, sequence: 1)
        XCTAssertEqual(utcDate, "20260304")

        let expectedLocalDate = localStamp(fixed, format: "yyyyMMdd")
        let expectedTime = localStamp(fixed, format: "HHmmss")
        let got = ExportNaming.baseName(template: "{localdate}_{time}", item: item, sequence: 1)
        XCTAssertEqual(got, "\(expectedLocalDate)_\(expectedTime)")
    }

    func testCameraTokenUsesShorthandAndFallsBack() {
        let fixed = date("2026-03-04 23:30:00")
        let withKey = ExportItem(id: "1", name: "L1030433", captureDate: fixed,
                                 cameraKey: "leica|sl3")
        XCTAssertEqual(ExportNaming.baseName(template: "{camera}_{name}", item: withKey, sequence: 1),
                       "sl3_L1030433")

        let withoutKey = ExportItem(id: "2", name: "L1030433", captureDate: fixed)
        XCTAssertEqual(ExportNaming.baseName(template: "{camera}_{name}", item: withoutKey,
                                             sequence: 1),
                       "camera_L1030433")
    }

    func testCameraTokenIsSanitizedInFilenames() {
        let fixed = date("2026-03-04 23:30:00")
        let item = ExportItem(id: "1", name: "L1030433", captureDate: fixed,
                              cameraKey: "leica|SL 3")
        XCTAssertEqual(ExportNaming.baseName(template: "{camera}_{name}", item: item, sequence: 1),
                       "SL_3_L1030433")
    }

    func testMissingCaptureDateLeavesLocalDateAndTimeEmpty() {
        let item = ExportItem(id: "1", name: "L1030433")
        XCTAssertEqual(ExportNaming.localDateStamp(nil), "")
        XCTAssertEqual(ExportNaming.timeStamp(nil), "")
        XCTAssertEqual(ExportNaming.baseName(template: "{localdate}{time}{name}", item: item,
                                             sequence: 1),
                       "L1030433")
    }

    func testOldTemplateStillExpandsAsBefore() {
        let item = ExportItem(id: "1", name: "L1030433",
                              captureDate: date("2026-03-04 05:06:07"), rating: 4)
        let got = ExportNaming.baseName(template: "{date}_{name}_r{rating}_{seq}",
                                        item: item, sequence: 7)
        XCTAssertEqual(got, "20260304_L1030433_r4_0007")
    }
}
