import XCTest
import AppKit
import GRDB
import PhotonsCatalog
import PhotonsCore
import PhotonsLocalization
@testable import PhotonsUI

/// 792 — 「合成全景」 right-click entry: three real browser menus, disabled reasons, action callback,
/// and the no-handler path into `PanoramaWindowController.shared`.
@MainActor
final class PanoramaMenuUITests: XCTestCase {

    private var workDir: URL!
    private var src: URL!
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-pano792-menu-\(UUID().uuidString)", isDirectory: true)
        src = workDir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
        try? FileManager.default.removeItem(at: workDir)
    }

    // MARK: - fixture

    private final class MemoryStore: FilterPersistence.Store, PhotoSortPreferences.Store {
        var filters: [String: String] = [:]
        var sort: [String: String] = [:]
        func storedFilterJSON(forKey key: String) -> String? { filters[key] }
        func storeFilterJSON(_ json: String, forKey key: String) { filters[key] = json }
        func removeFilterJSON(forKey key: String) { filters[key] = nil }
        func sortOrderRaw(forKey key: String) -> String? { sort[key] }
        func storeSortOrderRaw(_ raw: String?, forKey key: String) { sort[key] = raw }
    }

    private var catalog: Catalog!
    private var session: CatalogSession!

    private func makeSession(count: Int = 4) throws -> [Asset] {
        let url = workDir.appendingPathComponent("S792.\(LibraryLayout.packageExtension)", isDirectory: true)
        let setup = try Catalog.create(at: url)
        catalog = setup
        let root = try setup.ensureRoot(for: src, mode: .reference)

        var assets: [Asset] = []
        for i in 0 ..< count {
            let name = String(format: "IMG_%04d.dng", i)
            try Data([0x00]).write(to: src.appendingPathComponent(name))
            let asset = Asset(sourceRootId: root.id, relPath: name, filename: name,
                              ext: "dng", kind: .raw, size: 1, mtime: 0,
                              contentHash: UUID().uuidString,
                              width: 6000, height: 4000,
                              captureTime: String(format: "2026-01-01T10:%02d:00Z", i),
                              captureLocalDate: "2026-01-01 10:00",
                              cameraModel: "LEICA SL3", cameraKey: "leica|sl3")
            try setup.dbQueue.write { db in try asset.insert(db) }
            assets.append(asset)
        }

        let store = MemoryStore()
        let s = CatalogSession(filterStore: store, sortPreferenceStore: store,
                               remembersRecentLibrary: false)
        try s.open(url)
        s.setSortOrder(.newestFirst)
        session = s
        return assets
    }

    private struct Surfaces {
        let grid: AssetGridController
        let strip: FilmstripController
        let pane: BrowserPaneController
    }

    private func makeSurfaces() -> Surfaces {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1600, height: 1200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1600, height: 1200))
        window.contentView = content
        windows.append(window)

        let grid = AssetGridController(session: session)
        _ = grid.view
        grid.view.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
        content.addSubview(grid.view)

        let strip = FilmstripController(session: session)
        _ = strip.view
        strip.view.frame = NSRect(x: 0, y: 800, width: 1600, height: WorkspaceLayout.filmstripHeight)
        content.addSubview(strip.view)

        let pane = BrowserPaneController(session: session)
        _ = pane.view
        _ = pane.applyLayout(in: CGSize(width: WorkspaceLayout.browserWidthDefault, height: 744))
        content.addSubview(pane.view)

        content.layoutSubtreeIfNeeded()
        pump(0.2)
        return Surfaces(grid: grid, strip: strip, pane: pane)
    }

    private func pump(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private func menus(_ surfaces: Surfaces) throws -> [String: NSMenu] {
        var out: [String: NSMenu] = [:]
        out["grid"] = try XCTUnwrap(surfaces.grid.menuForRightClick(nil))
        out["filmstrip"] = try XCTUnwrap(surfaces.strip.menuForRightClick(nil))
        surfaces.pane.prepareContextMenu()
        out["browser"] = surfaces.pane.contextMenu.menu
        return out
    }

    private func panoramaRows(in menu: NSMenu, title: String = "合成全景") -> [NSMenuItem] {
        menu.items.filter { $0.title == title }
    }

    // MARK: - ① title + three surfaces + no duplicates

    func testThePanoramaRowIsEnabledInAllThreeBrowsers() throws {
        let assets = try makeSession(count: 4)
        let chosen = Array(assets.prefix(3))
        let surfaces = makeSurfaces()
        session.setSelection(Set(chosen.map(\.id)), anchor: chosen[0].id)
        pump(0.1)

        let first = try menus(surfaces)
        let second = try menus(surfaces)
        XCTAssertEqual(first.count, 3)
        for name in ["grid", "filmstrip", "browser"] {
            let menu = try XCTUnwrap(first[name])
            let again = try XCTUnwrap(second[name])
            let rows = panoramaRows(in: menu)
            XCTAssertEqual(rows.count, 1, "① \(name)：恰好一行「合成全景」")
            XCTAssertEqual(panoramaRows(in: again).count, 1, "① \(name)：重复打开菜单不得多一行")
            let row = try XCTUnwrap(rows.first)
            print("① \(name)：title=\"\(row.title)\" enabled=\(row.isEnabled) "
                  + "tooltip=\(row.toolTip ?? "nil") items=\(menu.items.map(\.title))")
            XCTAssertEqual(row.title, "合成全景", "① 逐字，无省略号")
            XCTAssertTrue(panoramaRows(in: menu, title: "合成全景…").isEmpty)
            XCTAssertTrue(row.isEnabled)
            XCTAssertEqual(row.toolTip, "用选中的 3 张照片合成全景")
            let hdrIndex = try XCTUnwrap(menu.items.firstIndex { $0.title == HDRMenuBuilder.title })
            let rowIndex = try XCTUnwrap(menu.items.firstIndex { $0 === row })
            XCTAssertGreaterThan(rowIndex, hdrIndex, "① \(name)：位于 HDR 行之后")
            XCTAssertFalse(menu.items.contains {
                $0.submenu?.items.contains(where: { $0.title == "合成全景" }) ?? false
            }, "① \(name)：不是「堆叠」子项")
        }
    }

    // MARK: - ② disabled reasons

    func testDisabledReasonsAndTooltipsAreAccurate() throws {
        let assets = try makeSession(count: 18)
        let surfaces = makeSurfaces()

        // 1 photo
        session.setSelection([assets[0].id], anchor: assets[0].id)
        pump(0.05)
        for (name, menu) in try menus(surfaces) {
            let row = try XCTUnwrap(panoramaRows(in: menu).first, "② \(name)：1 张时行仍必须在")
            print("②a \(name) 1 张 ⇒ enabled=\(row.isEnabled) tooltip=\(row.toolTip ?? "nil")")
            XCTAssertFalse(row.isEnabled)
            XCTAssertEqual(row.toolTip, "至少需要选中两张照片")
        }

        // 17 photos
        session.setSelection(Set(assets.prefix(17).map(\.id)), anchor: assets[0].id)
        pump(0.05)
        for (name, menu) in try menus(surfaces) {
            let row = try XCTUnwrap(panoramaRows(in: menu).first)
            print("②b \(name) 17 张 ⇒ enabled=\(row.isEnabled) tooltip=\(row.toolTip ?? "nil")")
            XCTAssertFalse(row.isEnabled)
            XCTAssertEqual(row.toolTip, "最多支持 16 张照片（已选 17 张）")
        }

        // Missing file (deleted on disk)
        try FileManager.default.removeItem(at: src.appendingPathComponent(assets[0].filename))
        session.setSelection([assets[0].id, assets[1].id], anchor: assets[0].id)
        pump(0.05)
        let deletedMenu = try XCTUnwrap(surfaces.grid.menuForRightClick(nil))
        let deletedRow = try XCTUnwrap(panoramaRows(in: deletedMenu).first)
        print("②c 文件被删 ⇒ enabled=\(deletedRow.isEnabled) tooltip=\(deletedRow.toolTip ?? "nil")")
        XCTAssertFalse(deletedRow.isEnabled)
        XCTAssertEqual(deletedRow.toolTip, "选中的照片有缺失文件：\(assets[0].filename)")

        // Asset row flagged missing=true (file still present)
        try catalog.dbQueue.write { db in
            try db.execute(sql: "UPDATE assets SET missing = 1 WHERE id = ?", arguments: [assets[2].id])
        }
        session.reload()
        let flagged = try XCTUnwrap(session.assets.first { $0.id == assets[2].id })
        XCTAssertTrue(flagged.missing, "fixture: asset.missing 必须为 true")
        session.setSelection([flagged.id, assets[3].id], anchor: assets[3].id)
        pump(0.05)
        let flaggedMenu = try XCTUnwrap(surfaces.strip.menuForRightClick(nil))
        let flaggedRow = try XCTUnwrap(panoramaRows(in: flaggedMenu).first)
        print("②d asset.missing ⇒ enabled=\(flaggedRow.isEnabled) tooltip=\(flaggedRow.toolTip ?? "nil")")
        XCTAssertFalse(flaggedRow.isEnabled)
        XCTAssertEqual(flaggedRow.toolTip, "选中的照片有缺失文件：\(flagged.filename)")

        // No library session
        let noSession = PanoramaMenuBuilder.item(session: nil,
                                                 target: PanoramaMenuTarget(session: nil),
                                                 selectedIDs: ["a", "b"])
        XCTAssertEqual(noSession.title, "合成全景")
        XCTAssertFalse(noSession.isEnabled)
        XCTAssertEqual(noSession.toolTip, "未打开库")
    }

    // MARK: - ③ action callback / order

    func testMenuActionHandsBackSelectionInLibraryOrder() throws {
        let assets = try makeSession(count: 4)
        let surfaces = makeSurfaces()
        // Deliberately a non-library order: the callback must still arrive in library order.
        let picked = [assets[2], assets[0], assets[3]]
        session.setSelection(Set(picked.map(\.id)), anchor: assets[2].id)
        pump(0.1)
        let expected = session.selectedAssets.map(\.id)
        XCTAssertEqual(expected, [assets[3].id, assets[2].id, assets[0].id])

        for (name, menu) in try menus(surfaces) {
            let row = try XCTUnwrap(panoramaRows(in: menu).first)
            let target = try XCTUnwrap(row.target as? PanoramaMenuTarget, "③ \(name)：target 类型")
            var captured: [[Asset]] = []
            target.openHandler = { captured.append($0) }
            _ = row.target?.perform(row.action, with: row)
            print("③ \(name)：calls=\(captured.count) ids=\(captured.first?.map(\.id) ?? [])")
            XCTAssertEqual(captured.count, 1)
            XCTAssertEqual(captured.first?.count, 3)
            XCTAssertEqual(captured.first?.map(\.id), expected)
        }

        // Action re-checks: a stale enabled menu with only 1 selected must not fire.
        let target = PanoramaMenuTarget(session: session)
        var staleCalls = 0
        target.openHandler = { _ in staleCalls += 1 }
        session.setSelection([assets[0].id], anchor: assets[0].id)
        target.openPressed(nil)
        XCTAssertEqual(staleCalls, 0, "③ 动作入口再次校验，1 张不打开窗口")
    }

    func testNilHandlerOpensSharedWindowAndUnderTwoIsIgnored() throws {
        let assets = try makeSession(count: 3)
        let surfaces = makeSurfaces()
        session.setSelection(Set(assets.map(\.id)), anchor: assets[0].id)
        pump(0.1)

        let menu = try XCTUnwrap(surfaces.grid.menuForRightClick(nil))
        let row = try XCTUnwrap(panoramaRows(in: menu).first)
        XCTAssertTrue(row.isEnabled)
        let shared = PanoramaWindowController.shared
        defer {
            shared.cancelAndClose()
            shared.window?.orderOut(nil)
            pump(0.3)
        }
        _ = row.target?.perform(row.action, with: row)
        pump(0.2)
        XCTAssertEqual(shared.presentedAssets.map(\.id), session.selectedAssets.map(\.id),
                       "③ openHandler 为 nil 走 shared.open")
        XCTAssertNotNil(shared.window, "③ 共享窗口应出现")
        XCTAssertEqual(shared.window?.title, "全景合成")

        let fresh = PanoramaWindowController()
        fresh.open(session: session, assets: [assets[0]])
        XCTAssertNil(fresh.window, "③ 不足 2 张直接忽略")
        fresh.open(session: session, assets: [])
        XCTAssertNil(fresh.window)
    }

    // MARK: - ⑫ localization keys

    func testPanoramaLocalizationKeysAreReadableInBothLanguages() throws {
        XCTAssertEqual(Loc.t("合成全景"), "合成全景")
        let previous = ProcessInfo.processInfo.environment["PHOTONS_LANGUAGE"]
        setenv("PHOTONS_LANGUAGE", "en", 1)
        defer {
            if let previous { setenv("PHOTONS_LANGUAGE", previous, 1) }
            else { unsetenv("PHOTONS_LANGUAGE") }
        }
        XCTAssertEqual(Loc.t("合成全景"), "Stitch Panorama")
        XCTAssertEqual(Loc.t("全景合成"), "Panorama Stitch")
        XCTAssertEqual(Loc.t("自动裁切到没有黑边"), "Auto-crop black borders")
        XCTAssertEqual(Loc.t("至少需要选中两张照片"), "Select at least two photos")
        XCTAssertEqual(Loc.t("预览失败：{0}", "x"), "Preview failed: x")
        XCTAssertEqual(Loc.t("{0} 张照片 · 输出 {1} × {2} · 视角 {3}° × {4}° · 对齐 {5} px",
                             "3", "100", "50", "60.0", "30.0", "1.25"),
                       "3 photos · Output 100 × 50 · View 60.0° × 30.0° · Align 1.25 px")
    }
}
