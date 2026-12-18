import XCTest
import PhotonsLocalization
@testable import PhotonsExport

/// 691 — `ExportPreset.summary` shows resampling / output sharpening only when non-default.
final class ExportSummary691Tests: XCTestCase {

    func testDefaultSummaryHasNoNewTokens() {
        let base = ExportPreset(format: .jpeg).summary
        XCTAssertFalse(base.contains(ExportResampling.lanczos3.displayName))
        XCTAssertFalse(base.contains("锐化"))
    }

    func testLanczosAndSharpeningAppearOnlyWhenActive() {
        var p = ExportPreset(format: .jpeg)
        p.resampling = .lanczos3
        XCTAssertTrue(p.summary.contains(ExportResampling.lanczos3.displayName))
        XCTAssertFalse(p.summary.contains("锐化"))

        var q = ExportPreset(format: .jpeg)
        q.outputSharpening = OutputSharpening(amount: 80, radius: 1.0, masking: 0)
        XCTAssertTrue(q.summary.contains(Loc.t("锐化 {0}%", String(describing: 80))))
        XCTAssertTrue(q.summary.contains("锐化 80%"))
        XCTAssertFalse(q.summary.contains(ExportResampling.lanczos3.displayName))

        var both = ExportPreset(format: .jpeg)
        both.resampling = .lanczos3
        both.outputSharpening = OutputSharpening(amount: 80, radius: 1.0, masking: 0)
        let resampleText = ExportResampling.lanczos3.displayName
        let sharpenText = Loc.t("锐化 {0}%", String(describing: 80))
        let r = both.summary.range(of: resampleText)
        let s = both.summary.range(of: sharpenText)
        XCTAssertNotNil(r)
        XCTAssertNotNil(s)
        if let r, let s {
            XCTAssertLessThan(r.lowerBound, s.lowerBound)
        }

        var rounded = ExportPreset(format: .jpeg)
        rounded.outputSharpening = OutputSharpening(amount: 80.4, radius: 1.301, masking: 0)
        XCTAssertTrue(rounded.summary.contains("锐化 80%"))

        var off = ExportPreset(format: .jpeg)
        off.outputSharpening = OutputSharpening(amount: 0, radius: 1.0, masking: 0)
        XCTAssertFalse(off.summary.contains("锐化"))
    }
}
