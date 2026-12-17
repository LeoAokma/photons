import XCTest
import AppKit
import PhotonsCatalog
import PhotonsLocalization
@testable import PhotonsUI

/// 666 — FilterBarView 保存筛选右键菜单的「重命名…」入口（接 655 的 rename API，无新增布局控件）。
@MainActor
final class SavedFilterRenameMenu666Tests: XCTestCase {

    private func makeBar() -> FilterBarView {
        FilterBarView(frame: NSRect(x: 0, y: 0, width: 800, height: FilterBarView.height))
    }

    private let activeFilter = CatalogFilter(slots: [
        FilterSlot(dimension: .rating, values: ["4"]),
    ])

    func testRenameEntryPresentAndOrdered() {
        let bar = makeBar()
        var renamed: [(String, String)] = []
        bar.savedFiltersProvider = { ["夜景"] }
        bar.onRenameSavedFilter = { renamed.append(($0, $1)) }

        bar.update(filter: activeFilter, cameraKeys: [])
        var entries = bar.savedFilterMenuEntries()
        let rename = entries.first { $0.command == .rename("夜景") }
        XCTAssertNotNil(rename)
        XCTAssertEqual(rename?.title, Loc.t("重命名「{0}」…", "夜景"))
        XCTAssertEqual(rename?.enabled, true)
        if let applyIndex = entries.firstIndex(of: SavedFilterMenuEntry(title: Loc.t("应用「{0}」", "夜景"), command: .apply("夜景"), enabled: true)),
           let renameIndex = entries.firstIndex(where: { $0.command == .rename("夜景") }),
           let deleteIndex = entries.firstIndex(where: { $0.command == .delete("夜景") }) {
            XCTAssertGreaterThan(renameIndex, applyIndex)
            XCTAssertLessThan(renameIndex, deleteIndex)
        } else {
            XCTFail("entries 缺少 apply/rename/delete")
        }

        bar.update(filter: .none, cameraKeys: [])
        entries = bar.savedFilterMenuEntries()
        let renameInactive = entries.first { $0.command == .rename("夜景") }
        XCTAssertNotNil(renameInactive)
        XCTAssertEqual(renameInactive?.title, Loc.t("重命名「{0}」…", "夜景"))
        XCTAssertEqual(renameInactive?.enabled, true)
    }

    func testRenameCallbackTrimsAndRejectsBlank() {
        let bar = makeBar()
        var renamed: [(String, String)] = []
        bar.onRenameSavedFilter = { renamed.append(($0, $1)) }

        bar.performRenameSavedFilter(from: "夜景", to: "  四星夜景  ")
        XCTAssertEqual(renamed.count, 1)
        XCTAssertEqual(renamed.first?.0, "夜景")
        XCTAssertEqual(renamed.first?.1, "四星夜景")

        bar.performRenameSavedFilter(from: "夜景", to: "   ")
        XCTAssertEqual(renamed.count, 1, "空白新名不触发回调")
    }

    func testContextMenuRenameItemHasActionAndTarget() {
        let bar = makeBar()
        bar.savedFiltersProvider = { ["夜景"] }
        bar.update(filter: activeFilter, cameraKeys: [])

        let menu = bar.savedFilterContextMenu()
        let renameItem = menu.items.first { $0.title == Loc.t("重命名「{0}」…", "夜景") }
        XCTAssertNotNil(renameItem)
        XCTAssertNotNil(renameItem?.action)
        XCTAssertNotNil(renameItem?.target)
        XCTAssertEqual(renameItem?.isEnabled, true)
    }
}
