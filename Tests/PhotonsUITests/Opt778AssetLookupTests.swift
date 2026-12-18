import XCTest
import AppKit
import GRDB
import PhotonsCatalog
import PhotonsCore
@testable import PhotonsUI

/// 778 — refresh loops map asset ids once per pass instead of scanning `session.assets` per visible
/// cell. These tests pin the map's first-match semantics and the visible-row cell state produced by
/// the grid/filmstrip refresh, the browser repaint and the selection update.
@MainActor
final class Opt778AssetLookupTests: XCTestCase {

    private var workDir: URL!
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        _ = NSApplication.shared
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-opt778-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        try? FileManager.default.removeItem(at: workDir)
    }

    // MARK: - fixtures

    private final class MemoryStore: FilterPersistence.Store, PhotoSortPreferences.Store {
        var filters: [String: String] = [:]
        var sort: [String: String] = [:]
        func storedFilterJSON(forKey key: String) -> String? { filters[key] }
        func storeFilterJSON(_ json: String, forKey key: String) { filters[key] = json }
        func removeFilterJSON(forKey key: String) { filters[key] = nil }
        func sortOrderRaw(forKey key: String) -> String? { sort[key] }
        func storeSortOrderRaw(_ raw: String?, forKey key: String) { sort[key] = raw }
    }

    private func asset(id: String, filename: String? = nil) -> Asset {
        Asset(id: id,
              sourceRootId: "root",
              relPath: "\(id).dng",
              filename: filename ?? "\(id).dng",
              ext: "dng",
              kind: .raw,
              size: 1024,
              mtime: 0,
              contentHash: "hash-\(id)",
              width: 6000,
              height: 4000)
    }

    private func makeLibrary(count: Int) throws -> CatalogSession {
        let folder = workDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let package = folder.appendingPathComponent("Opt778.\(LibraryLayout.packageExtension)", isDirectory: true)
        let setup = try Catalog.create(at: package)
        let src = folder.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let root = try setup.ensureRoot(for: src, mode: .reference)

        for i in 0..<count {
            let name = String(format: "IMG_%04d.dng", i)
            try Data([0x00]).write(to: src.appendingPathComponent(name))
            let asset = Asset(sourceRootId: root.id, relPath: name, filename: name, ext: "dng",
                              kind: .raw, size: 1, mtime: 0,
                              contentHash: UUID().uuidString,
                              width: 6000, height: 4000,
                              captureTime: String(format: "2026-01-01T10:%02d:00Z", i % 60),
                              captureLocalDate: "2026-01-01 10:00",
                              cameraModel: "LEICA SL3", cameraKey: "leica|sl3")
            try setup.dbQueue.write { db in try asset.insert(db) }
        }

        let store = MemoryStore()
        let session = CatalogSession(filterStore: store, sortPreferenceStore: store,
                                     remembersRecentLibrary: false)
        try session.open(package)
        session.setSortOrder(.newestFirst)
        XCTAssertEqual(session.assets.count, count)
        return session
    }

    private func pump(_ seconds: TimeInterval = 0.02) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
    }

    private func settle(_ turns: Int = 6) {
        for _ in 0..<turns { pump(0.02) }
    }

    private struct Surfaces {
        let pane: BrowserPaneController
        let grid: AssetGridController
        let strip: FilmstripController
    }

    private func makeSurfaces(_ session: CatalogSession) -> Surfaces {
        let window = TestWindows.make(contentRect: NSRect(x: 0, y: 0, width: 1600, height: 1100))
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 1600, height: 1100))
        windows.append(window)

        let grid = AssetGridController(session: session)
        _ = grid.view
        grid.view.frame = NSRect(x: 0, y: 300, width: 1200, height: 780)
        window.contentView?.addSubview(grid.view)

        let strip = FilmstripController(session: session)
        _ = strip.view
        strip.view.frame = NSRect(x: 0, y: 0, width: 1400, height: WorkspaceLayout.filmstripHeight)
        window.contentView?.addSubview(strip.view)

        let pane = BrowserPaneController(session: session)
        _ = pane.view
        pane.view.frame = NSRect(x: 1200, y: 0, width: 260, height: 600)
        _ = pane.applyLayout(in: CGSize(width: 260, height: 600))
        window.contentView?.addSubview(pane.view)

        TestWindows.show(window)
        window.contentView?.layoutSubtreeIfNeeded()
        settle(4)
        grid.view.layoutSubtreeIfNeeded()
        strip.view.layoutSubtreeIfNeeded()
        settle(4)
        return Surfaces(pane: pane, grid: grid, strip: strip)
    }

    private func rowCell(_ table: NSTableView, row: Int) -> PhotoRowCell? {
        table.view(atColumn: 0, row: row, makeIfNecessary: false) as? PhotoRowCell
    }

    private func visibleRange(_ table: NSTableView) -> Range<Int> {
        let range = table.rows(in: table.visibleRect)
        guard range.length > 0 else { return 0..<0 }
        return range.location..<(range.location + range.length)
    }

    // MARK: - map semantics

    func testAssetIndexMapMatchesFirstIndexForEmptyNormalAndDuplicateIDs() {
        XCTAssertTrue(AssetLookup.assetIndexMap([]).isEmpty)
        XCTAssertTrue(AssetLookup.assetMap([]).isEmpty)

        let normal = [asset(id: "a"), asset(id: "b"), asset(id: "c")]
        let normalMap = AssetLookup.assetIndexMap(normal)
        XCTAssertEqual(normalMap, ["a": 0, "b": 1, "c": 2])
        for asset in normal {
            XCTAssertEqual(normalMap[asset.id], normal.firstIndex(where: { $0.id == asset.id }))
        }

        let first = asset(id: "a", filename: "first-a.dng")
        let duplicate = asset(id: "a", filename: "duplicate-a.dng")
        let assets = [first, asset(id: "b"), duplicate, asset(id: "c")]
        let indexMap = AssetLookup.assetIndexMap(assets)
        XCTAssertEqual(indexMap["a"], 0, "a duplicate id must resolve to its first occurrence")
        XCTAssertEqual(indexMap["b"], 1)
        XCTAssertEqual(indexMap["c"], 3)
        XCTAssertNil(indexMap["missing"])
        XCTAssertEqual(indexMap.count, 3)

        for asset in assets {
            XCTAssertEqual(indexMap[asset.id], assets.firstIndex(where: { $0.id == asset.id }))
        }

        let assetMap = AssetLookup.assetMap(assets)
        XCTAssertEqual(assetMap["a"]?.filename, first.filename)
        XCTAssertEqual(assetMap["b"]?.id, "b")
        XCTAssertEqual(assetMap["c"]?.id, "c")
        XCTAssertNil(assetMap["missing"])
        XCTAssertEqual(assetMap.count, 3)
        for asset in assets {
            XCTAssertEqual(assetMap[asset.id], assets.first(where: { $0.id == asset.id }))
        }
    }

    // MARK: - grid + filmstrip refreshVisibleThumbnails

    func testRefreshVisibleThumbnailsPreservesVisibleCellAssetAndActiveState() throws {
        let session = try makeLibrary(count: 24)
        let surfaces = makeSurfaces(session)
        settle(4)

        let gridPaths = surfaces.grid.collectionView.indexPathsForVisibleItems()
        XCTAssertFalse(gridPaths.isEmpty, "fixture: grid must have visible cells")
        let targetID = try XCTUnwrap(gridPaths.compactMap {
            (surfaces.grid.collectionView.item(at: $0) as? AssetGridItem)?.cardView.asset?.id
        }.first, "fixture: a visible grid cell must carry an asset")

        session.selectOnly(targetID)
        settle(2)
        surfaces.grid.updateSelectionAndActive()
        surfaces.strip.updateSelectionAndActive()
        surfaces.grid.thumbnailRematerializeOnAppear()
        settle(2)

        let assetIDs = Set(session.assets.map(\.id))
        let visibleGrid = surfaces.grid.collectionView.indexPathsForVisibleItems()
        XCTAssertFalse(visibleGrid.isEmpty)
        for path in visibleGrid {
            let item = try XCTUnwrap(surfaces.grid.collectionView.item(at: path) as? AssetGridItem)
            let asset = try XCTUnwrap(item.cardView.asset)
            XCTAssertTrue(assetIDs.contains(asset.id), "visible grid cell must map to a session asset")
            XCTAssertEqual(item.cardView.isActive, asset.id == targetID,
                           "grid active ring must match the anchor after refreshing visible thumbnails")
        }

        surfaces.strip.refresh()
        settle(4)
        let visibleStrip = surfaces.strip.collectionView.indexPathsForVisibleItems()
        XCTAssertFalse(visibleStrip.isEmpty, "fixture: filmstrip must have visible cells")
        for path in visibleStrip {
            let cell = try XCTUnwrap(surfaces.strip.collectionView.item(at: path) as? FilmstripCell)
            let asset = try XCTUnwrap(cell.cardView.asset)
            XCTAssertTrue(assetIDs.contains(asset.id), "visible strip cell must map to a session asset")
            XCTAssertEqual(cell.cardView.isActive, asset.id == targetID,
                           "strip active ring must match the anchor after refreshing visible thumbnails")
        }
    }

    // MARK: - browser repaintVisibleRows + updateSelectionAndActive

    func testSelectionUpdateCoversEveryVisibleRowIncludingTheLast() throws {
        let session = try makeLibrary(count: 24)
        let pane = makeSurfaces(session).pane
        settle(4)
        let table = pane.photoListForTesting
        let visible = visibleRange(table)
        XCTAssertGreaterThan(visible.count, 1, "fixture: need at least two visible rows")
        XCTAssertLessThan(visible.count, table.numberOfRows, "fixture: need off-screen rows too")

        let firstRow = visible.lowerBound
        let lastRow = visible.upperBound - 1
        XCTAssertTrue(table.rect(ofRow: lastRow).intersects(table.visibleRect),
                      "fixture: the last row in the range must really intersect the viewport")
        let firstID = session.assets[firstRow].id
        let lastID = session.assets[lastRow].id

        session.selectOnly(lastID)
        pane.updateSelectionAndActive()
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: lastRow))
        for row in visible {
            let cell = try XCTUnwrap(rowCell(table, row: row))
            XCTAssertEqual(cell.assetID, session.assets[row].id)
            XCTAssertEqual(cell.isActiveLabel, row == lastRow,
                           "row \(row) (last visible \(lastRow)) active label must match the anchor")
        }

        session.setSelection([firstID, lastID], anchor: firstID)
        pane.updateSelectionAndActive()
        XCTAssertEqual(table.selectedRowIndexes, IndexSet([firstRow, lastRow]))
        for row in visible {
            let cell = try XCTUnwrap(rowCell(table, row: row))
            XCTAssertEqual(cell.isActiveLabel, row == firstRow,
                           "row \(row): active label must follow the new anchor")
        }

        session.setSelection([], anchor: nil)
        pane.updateSelectionAndActive()
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)
        for row in visible {
            let cell = try XCTUnwrap(rowCell(table, row: row))
            XCTAssertFalse(cell.isActiveLabel, "row \(row): deselected rows must not stay active")
        }

        session.selectOnly(lastID)
        pane.updateSelectionAndActive()
        let before = try XCTUnwrap(rowCell(table, row: lastRow))
        let reloadBefore = pane.listReloadCount
        XCTAssertTrue(session.setRatingForSelection(4))
        settle(6)
        let after = try XCTUnwrap(rowCell(table, row: lastRow))
        XCTAssertTrue(after === before, "metadata write must repaint the same row, not rebuild it")
        XCTAssertEqual(pane.listReloadCount, reloadBefore, "metadata write must not reload the list")
        XCTAssertTrue(after.lastDrawnBadges.contains("stars:4"),
                      "the last visible row must be repainted; badges \(after.lastDrawnBadges)")
        XCTAssertTrue(after.isActiveLabel, "repaint must preserve the anchor's active label")
        for row in visible {
            let cell = try XCTUnwrap(rowCell(table, row: row))
            XCTAssertEqual(cell.assetID, session.assets[row].id)
            XCTAssertEqual(cell.isActiveLabel, row == lastRow)
        }
    }

    func testRepaintVisibleRowsCarriesStackSummaryAndMetadataForVisibleStack() throws {
        let session = try makeLibrary(count: 16)
        let pane = makeSurfaces(session).pane
        settle(4)
        let table = pane.photoListForTesting
        let visible = visibleRange(table)
        XCTAssertGreaterThanOrEqual(visible.count, 2, "fixture: need two visible rows to stack")

        let firstID = session.assets[visible.lowerBound].id
        let secondID = session.assets[visible.lowerBound + 1].id
        session.setSelection([firstID, secondID], anchor: firstID)
        let summary = try XCTUnwrap(session.stackSelection())
        settle(8)

        let topRow = try XCTUnwrap(session.assets.firstIndex(where: { $0.id == summary.topID }))
        table.scrollRowToVisible(topRow)
        settle(4)
        session.selectOnly(summary.topID)
        pane.updateSelectionAndActive()

        let cell = try XCTUnwrap(rowCell(table, row: topRow))
        XCTAssertEqual(cell.assetID, summary.topID)
        XCTAssertEqual(cell.stackCount, summary.count)
        XCTAssertEqual(cell.stackKind, summary.kind)
        XCTAssertTrue(cell.isActiveLabel)
        XCTAssertTrue(cell.lastDrawnBadges.contains("stack:\(summary.count)"),
                      "fixture: stack badge must be drawn before the repaint; \(cell.lastDrawnBadges)")

        let reloadBefore = pane.listReloadCount
        XCTAssertTrue(session.setRatingForSelection(5))
        settle(6)
        let after = try XCTUnwrap(rowCell(table, row: topRow))
        XCTAssertTrue(after === cell, "metadata write must repaint the stacked row in place")
        XCTAssertEqual(pane.listReloadCount, reloadBefore)
        XCTAssertEqual(after.stackCount, summary.count,
                       "repaint must still carry the stack count from the mapped asset")
        XCTAssertEqual(after.stackKind, summary.kind)
        XCTAssertTrue(after.isActiveLabel)
        XCTAssertTrue(after.lastDrawnBadges.contains("stack:\(summary.count)"),
                      "stack badge must survive the repaint; \(after.lastDrawnBadges)")
        XCTAssertTrue(after.lastDrawnBadges.contains("stars:5"),
                      "new rating must reach the stacked row; \(after.lastDrawnBadges)")
    }

    // MARK: - benchmark (PHOTONS_BENCH=1 gate)

    func testLookupMapBenchmarkOldVsNew() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("set PHOTONS_BENCH=1 to measure Opt778 asset lookup")
        }
        let assets = (0..<5000).map { asset(id: "asset-\($0)") }
        let visibleIDs = (0..<80).map { assets[($0 * 61) % assets.count].id }

        let oldLookup: () -> Int = {
            var sum = 0
            for id in visibleIDs {
                sum &+= assets.firstIndex(where: { $0.id == id }) ?? -1
            }
            return sum
        }
        let newLookup: () -> Int = {
            let map = AssetLookup.assetIndexMap(assets)
            var sum = 0
            for id in visibleIDs {
                sum &+= map[id] ?? -1
            }
            return sum
        }

        XCTAssertEqual(oldLookup(), newLookup(), "the new map must resolve the same indexes")
        _ = oldLookup()
        _ = newLookup()

        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        let rounds = 7
        for round in 0..<rounds {
            if round % 2 == 0 {
                oldTimes.append(measure(oldLookup))
                newTimes.append(measure(newLookup))
            } else {
                newTimes.append(measure(newLookup))
                oldTimes.append(measure(oldLookup))
            }
        }
        let oldMedian = oldTimes.sorted()[rounds / 2]
        let newMedian = newTimes.sorted()[rounds / 2]
        print(String(format: "Opt778 bench 5000 assets x 80 visible: old %.3f ms · new %.3f ms · median of %d rounds",
                     oldMedian, newMedian, rounds))
        XCTAssertLessThan(newMedian, oldMedian,
                          "one id→index map plus 80 lookups must beat 80 linear scans")
    }

    private func measure(_ body: () -> Int) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = body()
        let end = DispatchTime.now().uptimeNanoseconds
        XCTAssertGreaterThan(result, 0)
        return Double(end - start) / 1_000_000.0
    }
}
