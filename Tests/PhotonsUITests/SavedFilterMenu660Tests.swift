import XCTest
import AppKit
import PhotonsCatalog
@testable import PhotonsUI

/// 660 — FilterBarView 的保存筛选右键菜单入口（无新增布局控件，不改几何）。
@MainActor
final class SavedFilterMenu660Tests: XCTestCase {

    private func makeBar() -> FilterBarView {
        FilterBarView(frame: NSRect(x: 0, y: 0, width: 800, height: FilterBarView.height))
    }

    private let activeFilter = CatalogFilter(slots: [
        FilterSlot(dimension: .rating, values: ["4"]),
    ])

    func testEntriesFollowFilterStateAndProvider() {
        let bar = makeBar()
        var names = ["夜景", "人像"]
        bar.savedFiltersProvider = { names }

        bar.update(filter: activeFilter, cameraKeys: [])
        var entries = bar.savedFilterMenuEntries()
        XCTAssertEqual(entries.map(\.command), [
            .saveCurrent,
            .apply("夜景"),
            .apply("人像"),
            .rename("夜景"),
            .rename("人像"),
            .delete("夜景"),
            .delete("人像"),
        ])
        XCTAssertEqual(entries.map(\.enabled), [true, true, true, true, true, true, true])
        guard entries.count == 7 else { return }
        XCTAssertTrue(entries[0].title.contains("保存当前筛选"))
        XCTAssertTrue(entries[1].title.contains("夜景"))
        XCTAssertTrue(entries[2].title.contains("人像"))
        XCTAssertTrue(entries[3].title.contains("夜景"))
        XCTAssertTrue(entries[4].title.contains("人像"))
        XCTAssertTrue(entries[5].title.contains("夜景"))
        XCTAssertTrue(entries[6].title.contains("人像"))

        bar.update(filter: .none, cameraKeys: [])
        entries = bar.savedFilterMenuEntries()
        XCTAssertEqual(entries.first?.command, .saveCurrent)
        XCTAssertEqual(entries.first?.enabled, false)
        XCTAssertEqual(entries.count, 7, "其它条目仍在")

        names = []
        entries = bar.savedFilterMenuEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.command, .saveCurrent)
    }

    func testCommandsForwardToCallbacks() {
        let bar = makeBar()
        var applied: [String] = []
        var deleted: [String] = []
        var saved: [String] = []
        bar.onApplySavedFilter = { applied.append($0) }
        bar.onDeleteSavedFilter = { deleted.append($0) }
        bar.onSaveSavedFilter = { saved.append($0) }

        bar.performSavedFilterCommand(.apply("夜景"))
        XCTAssertEqual(applied, ["夜景"])

        bar.performSavedFilterCommand(.delete("人像"))
        XCTAssertEqual(deleted, ["人像"])

        bar.performSaveCurrentFilter(named: "  新组  ")
        XCTAssertEqual(saved, ["新组"])
    }

    func testContextMenuMirrorsEntries() {
        let bar = makeBar()
        bar.savedFiltersProvider = { ["夜景", "人像"] }
        bar.update(filter: activeFilter, cameraKeys: [])

        let entries = bar.savedFilterMenuEntries()
        let menu = bar.savedFilterContextMenu()
        XCTAssertEqual(menu.items.map(\.title), entries.map(\.title))
        XCTAssertEqual(menu.items.map(\.isEnabled), entries.map(\.enabled))
        for item in menu.items {
            XCTAssertNotNil(item.target)
            XCTAssertNotNil(item.action)
        }

        XCTAssertNotNil(bar.menu(for: NSEvent()), "provider 非 nil 时有右键菜单")
        bar.savedFiltersProvider = nil
        XCTAssertNil(bar.menu(for: NSEvent()), "provider 置 nil 后无右键菜单")
    }

    func testLayoutUnchangedBySavedFilters() {
        let bar = makeBar()
        bar.update(filter: activeFilter, cameraKeys: [])
        bar.layoutSubtreeIfNeeded()
        bar.needsLayout = true
        bar.layoutSubtreeIfNeeded()
        let dimensionWithout = bar.dimensionButtonFrame
        let clearWithout = bar.clearButtonFrame

        bar.savedFiltersProvider = { ["夜景", "人像"] }
        bar.needsLayout = true
        bar.layoutSubtreeIfNeeded()
        XCTAssertEqual(bar.dimensionButtonFrame, dimensionWithout)
        XCTAssertEqual(bar.clearButtonFrame, clearWithout)
    }
}
