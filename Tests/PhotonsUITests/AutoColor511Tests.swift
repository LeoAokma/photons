import XCTest
import AppKit
import PhotonsCatalog
import PhotonsCore
@testable import PhotonsUI

/// 派单 511 — §3.2.3 的「已达目标 ⇒ 不写文档（历史行数不变）」，用真会话 + 真渲染量一次。
///
/// 核心测（`AutoColor511Tests.testAtTargetIsZeroAndEmpty`）已经证明 `plan2D` 返回 0 + 0；
/// 这里补上「0 + 0 不铸历史行」的接线证据。把两个滑块放在自动上限**之上**是最强的构造：
/// 511 的结果是 `max(floor, lift)` 且 lift ≤ 8，没有一个合法的 raise，所以 `autoColor()` 必须
/// 返回 nil、文档逐位不变、`history.count` 不动。
@MainActor
final class AutoColor511Tests: XCTestCase {

    private func rawFixture() throws -> URL {
        let candidates = [
            ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"],
            NSString(string: "~/Desktop/test/L1030433.dng").expandingTildeInPath,
        ].compactMap { $0 }
        for c in candidates where FileManager.default.isReadableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        throw XCTSkip("no RAW fixture; set PHOTONS_TEST_RAW")
    }

    private func makeController(url: URL, identity: String,
                                session: CatalogSession) throws -> LoupeController {
        session.mode = .loupe
        let loupe = LoupeController(session: session)
        loupe.autoRenderEnabled = false
        _ = loupe.view
        _ = try loupe.makeFrame(url: url, viewport: ImageSize(width: 800, height: 600),
                                decodeScale: 0.125, edit: session.edit)
        return loupe
    }

    /// 2026-11-27 `602ae8b6` 之后的口径：测量先把 vibrance / saturation 归零，写回是**绝对**值
    /// （plan 给 4/1.75 就覆盖文档的 60/25），只有「解出的绝对值和文档已相同」才是 no-op。
    /// 旧名保留（不删用例名）；「已达自动上限 ⇒ 不写」的旧断言已随 602ae8b6 失效。
    func testAlreadyAtTheAutomaticCeilingDoesNotWriteAHistoryRow() throws {
        let url = try rawFixture()
        let session = CatalogSession()
        let loupe = try makeController(url: url, identity: "511-at-target", session: session)

        session.applyEdit {
            $0.color.vibrance = AutoColor.maxVibrance
            $0.color.saturation = AutoColor.maxSaturation
        }
        XCTAssertTrue(session.commitEdit(label: "已饱和"))
        let before = session.edit
        let history = session.history.count

        // 依据：602ae8b6（绝对写回 + 归零测量）；文档在自动上限之上不再是 no-op，而是被绝对值覆盖。
        let written = try XCTUnwrap(loupe.autoColor(),
                                    "602ae8b6：归零测量后按绝对值写回，不再是 0 + 0 no-op")
        let plan = try XCTUnwrap(loupe.lastAutoColorPlanForTesting, "写入后必须留下 plan")
        XCTAssertEqual(session.edit.color.vibrance, plan.vibrance, accuracy: 1e-9,
                       "602ae8b6：vibrance 写回 = plan 绝对值（可低于原文档的 60）")
        XCTAssertEqual(session.edit.color.saturation, plan.saturation, accuracy: 1e-9,
                       "602ae8b6：saturation 写回 = plan 绝对值（可低于原文档的 25）")
        XCTAssertEqual(written, plan.vibrance, accuracy: 1e-9)
        XCTAssertLessThan(session.edit.color.vibrance, before.color.vibrance,
                          "602ae8b6：归零测量解出的绝对值覆盖手推到上限之上的 60")
        XCTAssertLessThan(session.edit.color.saturation, before.color.saturation,
                          "602ae8b6：归零测量解出的绝对值覆盖手推到上限之上的 25")
        XCTAssertEqual(session.history.count, history + 1,
                       "602ae8b6：绝对写回改了文档 ⇒ 铸一条历史行")
        XCTAssertNil(loupe.lastAutoColorNoOpReasonForTesting, "真正写入了就不该有 no-op 原因")

        // 第二下才是真正的 no-op：解出的绝对值与文档已相同（602ae8b6 commit message）。
        let settled = session.edit
        let historyAfterWrite = session.history.count
        XCTAssertNil(loupe.autoColor(), "602ae8b6：解出的绝对值与文档已相同 ⇒ 不写")
        XCTAssertEqual(session.edit, settled, "第二次按键文档逐位不变")
        XCTAssertEqual(session.history.count, historyAfterWrite, "第二次按键历史行数不变")
        XCTAssertEqual(loupe.lastAutoColorNoOpReasonForTesting, .alreadySaturated)
    }

    /// **518 旧口径已由 `602ae8b6`（2026-11-27）推翻**：自动颜色现在是归零测量 + **绝对**写回，
    /// 文档手推到自动上限之上（`vibrance = 80` / `saturation = 40`）也会被解出的绝对值覆盖。
    /// 保留用例名（不删）；改为断言 全部自动 真的量了一次、写回值等于 plan 绝对值，且可以低于手改值。
    ///
    /// 旧断言（plan 地板 ≥ 80、写回不许下调、历史行只升不降）是 511 的「只升不降」口径；
    /// `c03a48c7`（579）改 `AutoColorCard496Tests` 时已注明这份契约留待另行裁定，即本单 652。
    func testDocumentAboveTheCeilingIsNotLoweredByAutoAll() throws {
        let url = try rawFixture()
        let session = CatalogSession()
        let loupe = try makeController(url: url, identity: "518-above-ceiling", session: session)

        session.applyEdit {
            $0.color.vibrance = 80
            $0.color.saturation = 40
        }
        XCTAssertTrue(session.commitEdit(label: "手动调到上限之上"))
        let before = session.edit
        let historyBefore = session.history.count

        _ = loupe.autoAll()
        if loupe.lastAutoColorPlanForTesting == nil { _ = loupe.autoDevelop() }

        let metrics = try XCTUnwrap(loupe.lastAutoColorMetricsForTesting,
                                    "自动颜色必须真的量了一次")
        let plan = try XCTUnwrap(loupe.lastAutoColorPlanForTesting, "自动颜色必须留下写回的 plan")
        print(String(format: "652 UI · metrics p50 %.4f p95 %.4f · plan v %.2f s %.2f"
                     + " · doc v %.2f s %.2f · passes %d",
                     metrics.chromaP50, metrics.chromaP95,
                     plan.vibrance, plan.saturation,
                     session.edit.color.vibrance, session.edit.color.saturation,
                     loupe.lastAutoCompositePassCountForTesting))
        // 依据：602ae8b6（测量归零 + 绝对写回）；旧「地板 ≥ 80 / 40、不许下调」断言已不适用。
        XCTAssertEqual(session.edit.color.vibrance, plan.vibrance, accuracy: 1e-9,
                       "602ae8b6：写回 vibrance = plan 绝对值（允许低于手改 80）")
        XCTAssertEqual(session.edit.color.saturation, plan.saturation, accuracy: 1e-9,
                       "602ae8b6：写回 saturation = plan 绝对值（允许低于手改 40）")
        XCTAssertLessThan(session.edit.color.vibrance, before.color.vibrance,
                          "602ae8b6：归零测量解出的绝对值覆盖手改 80")
        XCTAssertLessThan(session.edit.color.saturation, before.color.saturation,
                          "602ae8b6：归零测量解出的绝对值覆盖手改 40")
        XCTAssertEqual(session.history.count, historyBefore + 1,
                       "602ae8b6：绝对写回改了文档 ⇒ 铸一条历史行")
        let row = try XCTUnwrap(session.history.snapshots.last, "新增的历史行必须可读")
        XCTAssertEqual(row.edit.color.vibrance, plan.vibrance, accuracy: 1e-9,
                       "历史行里的 vibrance = plan 绝对值")
        XCTAssertEqual(row.edit.color.saturation, plan.saturation, accuracy: 1e-9,
                       "历史行里的 saturation = plan 绝对值")
    }
}
