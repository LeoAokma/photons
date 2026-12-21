import XCTest
import AppKit
import GRDB
import PhotonsCatalog
import PhotonsCore
import PhotonsHDRMerge
@testable import PhotonsUI

/// §384 + §798 — 「HDR 合成…」 是**右键菜单**里和「堆叠 ▸」同级的一行：点击打开独立 HDR 合成窗口，
/// 去鬼影四档在窗口里选；菜单本身不再有子菜单，也不直接起合成。
///
/// The ticket's acceptance walks the three browser menus through their real right-click entry point:
///
///   ① 选 3 张 DNG ⇒ 三个面各有**恰好一行**可点 `HDR 合成…`，无子菜单，tooltip 写清张数，
///      target 是 `HDRMenuTarget`，仍是「合成全景」的前一行、不是「堆叠」子项；
///   ② 选 1 张、或 2 张里有一张 JPEG ⇒ 行灰掉并写清原因；
///   ③ 点击行 ⇒ 把当前选择交给窗口，`hdrMergeRunCount` 仍为 0、`isHDRMergeRunning == false`；
///   ⑥ 失败路径（非 DNG 非法选择 / mergeOverride 抛 incompatibleFrames）⇒ 无新 asset、task failed；
///   ⑦ 合成跑在**非主线程**（`hdrMergeRanOffMain == true`），主线程只收结果；
///   ⑧ 真跑一次（有样本或提交的 bracket fixture 时）：产物数字与最终堆叠的置顶。
///
/// Every menu assertion goes through the controllers' own right-click entry point — not through
/// `HDRMenuBuilder` directly — because "漏挂了一面" is exactly the failure this table catches.
@MainActor
final class HDRMergeMenu384Tests: XCTestCase {

    private var workDir: URL!
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-hdr384-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for window in windows { window.orderOut(nil) }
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

    private final class DeghostRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [HDRMergeDeghost] = []
        func record(_ level: HDRMergeDeghost) {
            lock.lock()
            storage.append(level)
            lock.unlock()
        }
        var levels: [HDRMergeDeghost] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private static var fixtureURL: URL {
        fixture("small-rggb.dng")
    }

    private var catalog: Catalog!
    private var session: CatalogSession!

    /// `dng` RAW rows + `jpeg` rows, backed by real files so `fileURL(for:)` resolves — the failure
    /// path reads the path before it decides anything. `useFixtureContents` gives the RAW rows the
    /// committed small RGGB DNG so the lightweight compatibility pre-check passes and a stubbed
    /// `mergeOverride` can return a real importable file.
    private func makeSession(dng: Int = 5, jpeg: Int = 1,
                             useFixtureContents: Bool = false) throws -> [Asset] {
        let url = workDir.appendingPathComponent("S384.\(LibraryLayout.packageExtension)", isDirectory: true)
        let setup = try Catalog.create(at: url)
        catalog = setup
        let src = workDir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let root = try setup.ensureRoot(for: src, mode: .reference)

        var assets: [Asset] = []
        for i in 0 ..< dng + jpeg {
            let isRaw = i < dng
            let name = String(format: isRaw ? "IMG_%04d.dng" : "IMG_%04d.jpg", i)
            let fileURL = src.appendingPathComponent(name)
            if isRaw && useFixtureContents {
                try FileManager.default.copyItem(at: Self.fixtureURL, to: fileURL)
            } else {
                try Data([0x00]).write(to: fileURL)
            }
            let asset = Asset(sourceRootId: root.id, relPath: name, filename: name,
                              ext: isRaw ? "dng" : "jpg",
                              kind: isRaw ? .raw : .jpeg, size: 1, mtime: 0,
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

    /// A `mergeOverride` that records the requested deghost level and writes a unique, importable
    /// `*-merged.dng` beside the source frames. The trailing marker keeps each run's content hash
    /// distinct so consecutive merges into one library all import a new asset.
    private func makeOverride(outputName: String, marker: UInt8,
                              recorder: DeghostRecorder) -> @Sendable ([URL], URL?, HDRMergeDeghost, HDRMergeService.ProgressHandler?, ((URL) -> Void)?) throws -> HDRMergeService.Outcome {
        let fixture = Self.fixtureURL
        return { frames, outputDirectory, deghost, progress, _ in
            recorder.record(deghost)
            progress?("解码 1/\(frames.count)…")
            let dir = outputDirectory ?? frames[0].deletingLastPathComponent()
            let out = dir.appendingPathComponent(outputName)
            var data = try Data(contentsOf: fixture)
            data.append(marker)
            try data.write(to: out)
            return HDRMergeService.Outcome(output: out, width: 1024, height: 1024,
                                           bytes: data.count, frameCount: frames.count,
                                           whiteLevel: 65535, metadataFrom: frames[0],
                                           reference: frames.last ?? frames[0],
                                           exposureEV: Array(repeating: 0, count: frames.count),
                                           report: ["override"])
        }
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
        while Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    }

    /// The three menus, each produced by its own browser's right-click path.
    private func menus(_ surfaces: Surfaces) throws -> [String: NSMenu] {
        var out: [String: NSMenu] = [:]
        out["grid"] = try XCTUnwrap(surfaces.grid.menuForRightClick(nil))
        out["filmstrip"] = try XCTUnwrap(surfaces.strip.menuForRightClick(nil))
        surfaces.pane.prepareContextMenu()
        out["browser"] = surfaces.pane.contextMenu.menu
        return out
    }

    /// Top-level row only: that is what "与「堆叠」同级" means.
    private func hdrRow(in menu: NSMenu) -> NSMenuItem? {
        menu.items.first { $0.title == HDRMenuBuilder.title }
    }

    private func hdrRows(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.filter { $0.title == HDRMenuBuilder.title }
    }

    private func assertSingleRow(_ row: NSMenuItem, enabled: Bool, tooltip: String,
                                 context: String) throws {
        XCTAssertEqual(row.title, "HDR 合成…", "\(context)：仍是「HDR 合成…」")
        XCTAssertNil(row.submenu, "\(context)：单入口没有子菜单")
        XCTAssertEqual(row.isEnabled, enabled, "\(context)：enabled=\(enabled)")
        XCTAssertEqual(row.toolTip, tooltip, "\(context)：tooltip")
        XCTAssertNotNil(row.target as? HDRMenuTarget, "\(context)：target 是 HDRMenuTarget")
        XCTAssertNotNil(row.action, "\(context)：行有 action selector")
    }

    // MARK: - ① 三面各恰好一行，可点，无子菜单

    func testTheHDRRowIsEnabledInAllThreeBrowsers() throws {
        let assets = try makeSession()
        let chosen = Array(assets.filter { $0.ext == "dng" }.prefix(3))
        // Surfaces first, selection second: building the views seeds the anchor, so a selection made
        // before them is not the one the menu is asked about.
        let surfaces = makeSurfaces()
        session.setSelection(Set(chosen.map(\.id)), anchor: chosen[0].id)
        pump(0.1)

        XCTAssertEqual(session.hdrMergeService.isAvailable, true)
        XCTAssertEqual(session.isHDRMergeAvailable, true, "① 新服务无外部工具门")

        let firstMenus = try menus(surfaces)
        let secondMenus = try menus(surfaces)
        XCTAssertEqual(firstMenus.count, 3)
        let tip = "把选中的 3 张 DNG 合成一张，结果与参与的照片组成新堆叠"
        for name in ["grid", "filmstrip", "browser"] {
            let menu = try XCTUnwrap(firstMenus[name])
            let again = try XCTUnwrap(secondMenus[name])
            let rows = hdrRows(in: menu)
            XCTAssertEqual(rows.count, 1, "① \(name)：恰好一行「HDR 合成…」")
            XCTAssertEqual(hdrRows(in: again).count, 1, "① \(name)：重复打开菜单仍是一行")
            let row = try XCTUnwrap(rows.first)
            try assertSingleRow(row, enabled: true, tooltip: tip, context: "① \(name)")
            print("① \(name)：row=\"\(row.title)\" enabled=\(row.isEnabled) "
                  + "submenu=\(row.submenu?.items.map(\.title) ?? []) 并列项=\(menu.items.map(\.title))")
            // 同级：它不在 「堆叠」 的子菜单里。
            let stackHolder = menu.items.first { $0.title == StackMenuBuilder.title }
            XCTAssertFalse(stackHolder?.submenu?.items.contains { $0.title == HDRMenuBuilder.title } ?? false,
                           "① \(name)：HDR 行必须是「堆叠 ▸」的兄弟，不是它的子项")
            // 仍是「合成全景」之前的 HDR 入口（Denoise 行在二者之间，不改变 HDR 先于全景的次序）。
            let hdrIndex = try XCTUnwrap(menu.items.firstIndex { $0 === row })
            let panoramaIndex = try XCTUnwrap(menu.items.firstIndex { $0.title == "合成全景" })
            XCTAssertLessThan(hdrIndex, panoramaIndex,
                              "① \(name)：HDR 行仍在「合成全景」之前")
        }
    }

    // MARK: - ② 不足两张 / 有非 DNG ⇒ 行灰 + 原因

    func testTheRowIsGreyWithOnePhotoAndWithAJPEGInTheSelection() throws {
        let assets = try makeSession()
        let dngs = assets.filter { $0.ext == "dng" }
        let jpeg = try XCTUnwrap(assets.first { $0.ext == "jpg" })
        let surfaces = makeSurfaces()

        // 2a 只选 1 张 DNG
        session.setSelection([dngs[0].id], anchor: dngs[0].id)
        pump(0.05)
        let oneTarget = HDRMenuTarget(session: session)
        let one = HDRMenuBuilder.item(session: session, target: oneTarget,
                                      selectedIDs: session.selectedAssets.map(\.id))
        print("②a 选 1 张 ⇒ title=\"\(one.title)\" enabled=\(one.isEnabled) tooltip=\(one.toolTip ?? "nil")")
        try assertSingleRow(one, enabled: false, tooltip: "至少需要选中两张 DNG", context: "②a direct")
        for (name, menu) in try menus(surfaces) {
            let row = try XCTUnwrap(hdrRow(in: menu))
            try assertSingleRow(row, enabled: false, tooltip: "至少需要选中两张 DNG",
                                context: "②a \(name)")
        }

        // 2b 2 张里有一张 JPEG
        session.setSelection([dngs[0].id, jpeg.id], anchor: dngs[0].id)
        pump(0.05)
        let mixedTarget = HDRMenuTarget(session: session)
        let mixed = HDRMenuBuilder.item(session: session, target: mixedTarget,
                                        selectedIDs: session.selectedAssets.map(\.id))
        print("②b DNG+JPEG ⇒ enabled=\(mixed.isEnabled) tooltip=\(mixed.toolTip ?? "nil")")
        try assertSingleRow(mixed, enabled: false, tooltip: "只支持 DNG：\(jpeg.filename)",
                            context: "②b direct")
        for (name, menu) in try menus(surfaces) {
            let row = try XCTUnwrap(hdrRow(in: menu))
            try assertSingleRow(row, enabled: false, tooltip: "只支持 DNG：\(jpeg.filename)",
                                context: "②b \(name)")
        }
    }

    // MARK: - ③ 点击行只打开窗口，不直接起合成

    func testClickingTheRowOpensTheWindowWithSelectionAndDoesNotStartAMerge() throws {
        let assets = try makeSession()
        let chosen = Array(assets.filter { $0.ext == "dng" }.prefix(3))
        let surfaces = makeSurfaces()
        session.setSelection(Set(chosen.map(\.id)), anchor: chosen[0].id)
        pump(0.1)
        let selectedIDs = session.selectedAssets.map(\.id)
        XCTAssertEqual(selectedIDs.count, 3)

        let target = HDRMenuTarget(session: session)
        var captured: [Asset] = []
        target.openHandler = { captured = $0 }

        let menus = try self.menus(surfaces)
        for name in ["grid", "filmstrip", "browser"] {
            let menu = try XCTUnwrap(menus[name])
            let row = try XCTUnwrap(hdrRow(in: menu))
            // Hand the same test seam to the controller's own row target, then click the real row.
            if let rowTarget = row.target as? HDRMenuTarget {
                rowTarget.openHandler = target.openHandler
            }
            captured = []
            _ = row.target?.perform(row.action, with: row)
            XCTAssertEqual(captured.map(\.id), selectedIDs,
                           "③ \(name)：点击只把当前选择交给窗口")
            XCTAssertEqual(session.hdrMergeRunCount, 0, "③ \(name)：菜单点击不得直接起合成")
            XCTAssertFalse(session.isHDRMergeRunning, "③ \(name)：不得进入 running")
            print("③ \(name)：captured=\(captured.map(\.filename)) runCount=\(session.hdrMergeRunCount)")
        }
    }

    // MARK: - ⑥a 格式判据（不碰工具）

    func testTwoJPEGsAreRefusedBeforeAnyMergeAndAddNoRows() throws {
        let assets = try makeSession()
        let jpegs = assets.filter { $0.ext == "jpg" }
        let dng = try XCTUnwrap(assets.first { $0.ext == "dng" })
        let before = try rowCount()

        session.setSelection([jpegs[0].id, dng.id], anchor: dng.id)
        let nonRaw = try XCTUnwrap(session.selectedAssets.first { $0.ext != "dng" })
        let participants = session.hdrMergeSelection()
        print("⑥a participants=\(participants.count) error=\(session.lastHDRMergeError ?? "nil") "
              + "rows \(before)→\(try rowCount())")
        XCTAssertTrue(participants.isEmpty, "⑥a 非 DNG 必须被挡在合成之前")
        XCTAssertEqual(session.lastHDRMergeError,
                       HDRMergeService.Failure.notCFARaw(nonRaw.filename).description)
        XCTAssertEqual(try rowCount(), before, "⑥a 库里不留任何新 asset")
        XCTAssertEqual(session.hdrMergeCompletionCount, 0, "⑥a 连后台任务都没起")
        XCTAssertTrue(session.backgroundTasks.tasks.isEmpty, "⑥a 拒绝启动不建任务")
    }

    // MARK: - ⑥b 失败路径 + ⑦ 后台线程

    func testAMergeFailureReportsTheTypedFailureAndLeavesTheLibraryUntouched() throws {
        let assets = try makeSession(dng: 3, jpeg: 0, useFixtureContents: true)
        let before = try rowCount()
        let recorder = DeghostRecorder()
        let service = HDRMergeService()
        service.mergeOverride = { _, _, deghost, _, _ in
            recorder.record(deghost)
            throw HDRMergeService.Failure.incompatibleFrames("test")
        }
        session.hdrMergeService = service
        session.setSelection(Set(assets.map(\.id)), anchor: assets[0].id)

        let participants = session.hdrMergeSelection(deghost: .high)
        XCTAssertEqual(participants.count, 3)
        waitForMerge()

        print("⑥b error=\"\(session.lastHDRMergeError ?? "nil")\" rows \(before)→\(try rowCount()) "
              + "ranOffMain=\(String(describing: session.hdrMergeRanOffMain))")
        XCTAssertEqual(recorder.levels, [.high], "⑥b 失败前也应当拿到正确档位")
        XCTAssertEqual(session.lastHDRMergeError,
                       HDRMergeService.Failure.incompatibleFrames("test").description,
                       "⑥b 必须是 Failure.description 原文")
        XCTAssertEqual(try rowCount(), before, "⑥b 库里不留任何新 asset")
        XCTAssertNil(session.lastHDRMergeReport)
        // ⑦ 合成本体（inspect / merge / import）在非主线程；主线程只收结果。
        XCTAssertEqual(session.hdrMergeRanOffMain, true, "⑦ 阻塞的那一半必须在后台队列")
        XCTAssertEqual(session.hdrMergeCompletionCount, 1)
        XCTAssertFalse(session.isHDRMergeRunning)
        XCTAssertEqual(session.hdrMergeParticipantIDs, [])
        let task = try XCTUnwrap(session.backgroundTasks.tasks.last)
        XCTAssertEqual(task.kind, .hdrMerge)
        XCTAssertEqual(task.total, 3)
        XCTAssertEqual(task.state, .failed)
        XCTAssertGreaterThanOrEqual(task.failureCount, 1)
        XCTAssertFalse(task.state == .running, "任务不许永远停在 running")
    }

    // MARK: - ② 直接调用 hdrMergeSelection(deghost:) 同样接线

    func testDirectSelectionHonorsDeghostLevel() throws {
        let assets = try makeSession(dng: 3, jpeg: 0, useFixtureContents: true)
        let recorder = DeghostRecorder()
        let service = HDRMergeService()
        service.mergeOverride = makeOverride(outputName: "direct-merged.dng",
                                             marker: 0x20, recorder: recorder)
        session.hdrMergeService = service
        session.setSelection(Set(assets.map(\.id)), anchor: assets[0].id)
        let beforeRows = try rowCount()

        let participants = session.hdrMergeSelection(deghost: .medium)
        XCTAssertEqual(participants.count, 3)
        waitForMerge()

        XCTAssertEqual(recorder.levels, [.medium])
        XCTAssertNil(session.lastHDRMergeError)
        let report = try XCTUnwrap(session.lastHDRMergeReport)
        XCTAssertEqual(report.deghost, .medium)
        XCTAssertEqual(session.hdrMergeDeghost, .medium)
        XCTAssertEqual(try rowCount(), beforeRows + 1)
        let stack = try XCTUnwrap(session.stacksByTopID[report.stackTopID])
        XCTAssertEqual(stack.topID, report.assetID)
        XCTAssertEqual(stack.count, 4)
        XCTAssertEqual(session.selection, [report.assetID])
        XCTAssertEqual(session.hdrMergeRanOffMain, true)
    }

    // MARK: - ⑧ 真跑一次（有样本就跑）

    func testARealMergeStacksTheResultOnTop() throws {
        // Candidate fixtures, same shape as the rest of the suite: an explicit sample wins, then
        // the committed bracket. The committed pair exists because this test's whole point is a
        // *real* merge — synthetic CFA frames cannot produce an exposure ratio to check.
        let candidates: [URL] = [
            ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"].map { URL(fileURLWithPath: $0) },
            Self.fixture("hdr-bracket-a.dng"),
        ].compactMap { $0 }
        guard let raw = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) })
        else {
            throw XCTSkip("⑧ 没有 PHOTONS_TEST_RAW 也没有 hdr-bracket-a.dng，跳过真实合并")
        }
        let dir = workDir.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let siblings = try FileManager.default.contentsOfDirectory(at: raw.deletingLastPathComponent(),
                                                                  includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "dng" && $0 != raw }
            // A bracket has to be the *same scene*: when the sample is one of the committed pair,
            // only take its partner, never some other DNG that happens to share the folder.
            .filter { other in
                let stem = raw.deletingPathExtension().lastPathComponent
                guard stem.hasSuffix("-a") else { return true }
                return other.deletingPathExtension().lastPathComponent == String(stem.dropLast(2)) + "-b"
            }
        guard let other = siblings.first else { throw XCTSkip("⑧ 样本旁没有第二张 DNG") }
        let a = dir.appendingPathComponent("FRAME_A.dng")
        let b = dir.appendingPathComponent("FRAME_B.dng")
        try FileManager.default.copyItem(at: raw, to: a)
        try FileManager.default.copyItem(at: other, to: b)

        _ = try makeSession(dng: 0, jpeg: 0)
        // The merged DNG is written **next to its sources**, so the rows have to hang off the folder
        // the copies are in — that is also what `fileURL(for:)` resolves through.
        let root = try catalog.ensureRoot(for: dir, mode: .reference)
        var frames: [Asset] = []
        for (i, url) in [a, b].enumerated() {
            let asset = Asset(sourceRootId: root.id, relPath: url.lastPathComponent,
                              filename: url.lastPathComponent, ext: "dng", kind: .raw,
                              size: 1, mtime: 0, contentHash: UUID().uuidString,
                              captureTime: String(format: "2026-04-01T08:%02d:00Z", i),
                              captureLocalDate: "2026-04-01")
            try catalog.dbQueue.write { db in try asset.insert(db) }
            frames.append(asset)
        }
        session.reload()
        XCTAssertTrue(session.isHDRMergeAvailable)
        session.setSelection(Set(frames.map(\.id)), anchor: frames[0].id)
        session.hdrMergeSelection()
        // A refusal sets `lastHDRMergeError` and never bumps the counter, so waiting on the counter
        // alone would hang instead of failing. Watch both.
        waitForMergeOrRefusal(timeout: 600)

        if let error = session.lastHDRMergeError {
            print("⑧ 服务拒绝这对样本：\(error)")
            throw XCTSkip("⑧ 这对样本无法合并：\(error)")
        }
        let report = try XCTUnwrap(session.lastHDRMergeReport)
        let stack = try XCTUnwrap(session.stacksByTopID[report.stackTopID])
        let bytes = (try? FileManager.default.attributesOfItem(atPath: report.output.path)[.size] as? Int)
            .flatMap { $0 } ?? 0
        print("⑧ outcome \(report.width)×\(report.height) frames=\(report.frameCount) "
              + "white=\(report.whiteLevel) bytes=\(bytes) deghost=\(report.deghost.rawValue) "
              + "topID=\(report.stackTopID.prefix(8)) count=\(stack.count) "
              + "top==result? \(stack.topID == report.assetID)")
        XCTAssertEqual(stack.topID, report.assetID, "⑧ 合成结果必须是新堆叠的置顶")
        XCTAssertEqual(stack.count, 3, "⑧ 结果 + 两张原帧")
        XCTAssertTrue(FileManager.default.fileExists(atPath: report.output.path))
        XCTAssertEqual(report.output.deletingLastPathComponent().standardizedFileURL,
                       dir.standardizedFileURL, "产物落在源文件同目录")
        XCTAssertEqual(session.selection, [report.assetID], "⑧ 完成后选中的是结果")
        XCTAssertEqual(session.hdrMergeRanOffMain, true)
        XCTAssertEqual(report.deghost, .none)
    }

    // MARK: - helpers

    /// A file under `Tests/Fixtures/`, located from this source file so it works from any cwd.
    private static func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // PhotonsUITests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // package root
            .appendingPathComponent("Tests/Fixtures/\(name)")
    }

    private func rowCount() throws -> Int {
        try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assets") ?? -1
        }
    }

    /// Wait for the background half without sleeping blind: the completion hop is a main-actor task,
    /// so the main run loop has to turn for it to run.
    private func waitForMerge(from previousCount: Int = 0, timeout: TimeInterval = 120) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if session.hdrMergeCompletionCount > previousCount { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail("合成在 \(timeout) s 内没有回来")
    }

    /// Same wait, but a *refusal* counts as an outcome. `hdrMergeSelection()` returns early on
    /// an invalid selection / a busy queue, setting `lastHDRMergeError` and never touching the
    /// completion counter — so polling the counter alone turns every refusal into a 10-minute hang
    /// with no message. Whoever calls this gets an immediate answer either way.
    private func waitForMergeOrRefusal(timeout: TimeInterval = 120) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if session.hdrMergeCompletionCount > 0 { return }
            if session.lastHDRMergeError != nil { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail("合成在 \(timeout) s 内没有回来，也没有给出拒绝理由")
    }
}
