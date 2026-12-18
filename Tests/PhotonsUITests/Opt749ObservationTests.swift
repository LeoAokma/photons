import XCTest
import AppKit
import ImageIO
import PhotonsCatalog
import PhotonsCore
@testable import PhotonsUI

/// 749 — observation storm in `WorkspaceRootView`.
///
/// `editRevision` ticks (a slider drag) must not re-enter `showModule` and request a non-debounced
/// `scheduleRender()` / full-window layout. The loupe's own 50 ms debounced edit render still owns
/// the pixels. Mode/photo switches keep requesting a scheduled render, and identical top-bar /
/// forward-compat-notice updates are idempotent.
@MainActor
final class Opt749ObservationTests: XCTestCase {

    private var workDir: URL!
    private var windows: [NSWindow] = []
    private var cacheDirs: [URL] = []

    override func setUpWithError() throws {
        _ = NSApplication.shared
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-opt749-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        for dir in cacheDirs { try? FileManager.default.removeItem(at: dir) }
        cacheDirs.removeAll()
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
        workDir = nil
    }

    // MARK: - fixtures / timing

    private func rawFixture() throws -> URL {
        var candidates: [String] = []
        if let env = ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"], !env.isEmpty {
            candidates.append(NSString(string: env).expandingTildeInPath)
        }
        candidates.append(NSString(string: "~/Desktop/test/L1030433.dng").expandingTildeInPath)
        for candidate in candidates where FileManager.default.isReadableFile(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }
        throw XCTSkip("no RAW fixture; set PHOTONS_TEST_RAW")
    }

    private func pump(_ seconds: TimeInterval = 0.005) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    @discardableResult
    private func waitFor(_ timeout: TimeInterval = 90, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            pump()
        }
        return condition()
    }

    private struct Library {
        let package: URL
        let assets: [Asset]
    }

    private func pixelSize(of url: URL) throws -> ImageSize {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return ImageSize(width: try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int),
                         height: try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? Int))
    }

    private func makeLibrary(realFiles: [URL] = [], syntheticCount: Int = 0) throws -> Library {
        let package = workDir.appendingPathComponent("Opt749-\(UUID().uuidString).\(LibraryLayout.packageExtension)")
        let catalog = try Catalog.create(at: package)
        let source = workDir.appendingPathComponent("src-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let root = try catalog.ensureRoot(for: source, mode: .reference)

        struct Row {
            let name: String
            let bytes: Int
            let width: Int
            let height: Int
        }
        var rows: [Row] = []
        for (index, file) in realFiles.enumerated() {
            let name = "opt749-\(index).dng"
            let destination = source.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: file)
            let size = try pixelSize(of: file)
            let bytes = (try FileManager.default.attributesOfItem(atPath: file.path)[.size]
                as? NSNumber)?.intValue ?? 1
            rows.append(Row(name: name, bytes: bytes, width: size.width, height: size.height))
        }
        for index in 0..<syntheticCount {
            let name = "opt749-fake-\(index).dng"
            try Data([0x00]).write(to: source.appendingPathComponent(name))
            rows.append(Row(name: name, bytes: 1, width: 9520, height: 6336))
        }

        var ids: [String] = []
        for row in rows {
            let id = UUID().uuidString
            ids.append(id)
            try catalog.dbQueue.write { db in
                try db.execute(sql: """
                    INSERT INTO assets (id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                        content_hash, width, height, camera_make, camera_model, lens,
                                        imported_at, missing)
                    VALUES ('\(id)', '\(root.id)', '\(row.name)', '\(row.name)', 'dng', 'raw',
                            \(row.bytes), 0, '\(UUID().uuidString)',
                            \(row.width), \(row.height),
                            'Leica Camera AG', 'Leica SL3', 'Vario-Elmarit-SL 24-90',
                            '2026-12-19T00:00:00Z', 0)
                    """)
            }
        }
        let assets = try ids.map { try XCTUnwrap(try catalog.asset(id: $0)) }
        return Library(package: package, assets: assets)
    }

    // MARK: - ① edit ticks do not schedule, debounced edit render still lands

    func testTenEditTicksDoNotRequestScheduledRenderAndDebouncedEditStillLands() throws {
        let raw = try rawFixture()
        let library = try makeLibrary(realFiles: [raw])
        let cacheDirectory = LibraryLayout(packageURL: library.package).cacheDirectory
        try? FileManager.default.removeItem(at: cacheDirectory)
        cacheDirs.append(cacheDirectory)

        let session = CatalogSession()
        try session.open(library.package)
        session.selectOnly(library.assets[0].id)

        let root = WorkspaceRootView(session: session)
        let window = TestWindows.make(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
        windows.append(window)
        window.contentView = root
        root.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        TestWindows.show(window)
        root.layoutSubtreeIfNeeded()
        pump(0.05)

        let loupe = root.loupeController
        loupe.collectsHistogram = false

        session.mode = .loupe
        root.showModule(for: .loupe)
        XCTAssertTrue(waitFor(180) {
            loupe.lastFrame != nil && loupe.lastFrame?.editRevision == session.editRevision
        }, "the first real frame never arrived")
        XCTAssertTrue(loupe.awaitPendingDevelopments(timeout: 180),
                      "the initial development never quiesced")
        pump(0.25)

        let scheduleBefore = root.moduleScheduleRenderRequestCountForTesting
        let noticeInvalidationsBefore = root.forwardCompatNoticeLayoutInvalidationCountForTesting
        let topBarInvalidationsBefore = root.topBar.updateLayoutRequestCountForTesting
        let layoutPassesBefore = root.workspaceLayoutPassCountForTesting
        let editRendersBefore = loupe.editRenderCount
        let editStartsBefore = loupe.editRenderStarts
        let viewRendersBefore = loupe.viewRenderCount
        let presentLogBefore = loupe.framePresentLog.count
        let revisionBefore = session.editRevision

        // Ten slider ticks while already in .loupe. Each one bumps editRevision and feeds the
        // observation bridges; the loupe's edit debounce is re-armed on every tick.
        for index in 0..<10 {
            session.applyEdit { $0.light.exposure = Double(index + 1) * 0.05 }
            pump(0.01)
        }
        XCTAssertEqual(session.editRevision, revisionBefore + 10, "ten ticks must bump ten times")

        let targetRevision = session.editRevision
        XCTAssertTrue(waitFor(120) {
            loupe.lastFrame?.editRevision == targetRevision
                && loupe.editRenderCount > editRendersBefore
        }, "the debounced edit render never landed for revision \(targetRevision); "
            + "lastFrame rev \(loupe.lastFrame?.editRevision ?? -1), "
            + "editRenderCount \(loupe.editRenderCount) (before \(editRendersBefore))")
        pump(0.1)

        let scheduleDelta = root.moduleScheduleRenderRequestCountForTesting - scheduleBefore
        let noticeInvalidations = root.forwardCompatNoticeLayoutInvalidationCountForTesting
            - noticeInvalidationsBefore
        let topBarInvalidations = root.topBar.updateLayoutRequestCountForTesting
            - topBarInvalidationsBefore
        let layoutPassDelta = root.workspaceLayoutPassCountForTesting - layoutPassesBefore
        let editRenderDelta = loupe.editRenderCount - editRendersBefore
        let editStartDelta = loupe.editRenderStarts - editStartsBefore
        let viewRenderDelta = loupe.viewRenderCount - viewRendersBefore
        let scheduledPresents = loupe.framePresentLog.dropFirst(presentLogBefore)
            .filter { $0.kind == "scheduled" }.count

        print("OPT749 metrics editTicks=10 scheduleDelta=\(scheduleDelta)"
            + " scheduledPresents=\(scheduledPresents)"
            + " editRenderStartsDelta=\(editStartDelta) editRenderDelta=\(editRenderDelta)"
            + " viewRenderDelta=\(viewRenderDelta)"
            + " noticeLayoutInvalidations=\(noticeInvalidations)"
            + " topBarLayoutInvalidations=\(topBarInvalidations)"
            + " rootLayoutPasses=\(layoutPassDelta)")

        XCTAssertEqual(scheduleDelta, 0,
                       "edit ticks still called showModule -> scheduleRender \(scheduleDelta) times")
        XCTAssertEqual(scheduledPresents, 0,
                       "edit ticks still produced \(scheduledPresents) .scheduled presents")
        XCTAssertEqual(noticeInvalidations, 0,
                       "edit ticks still invalidated the workspace layout \(noticeInvalidations) times")
        XCTAssertEqual(topBarInvalidations, 0,
                       "edit ticks still invalidated the top bar layout \(topBarInvalidations) times")
        XCTAssertEqual(layoutPassDelta, 0,
                       "edit ticks still ran \(layoutPassDelta) root layout passes")
        XCTAssertGreaterThanOrEqual(editStartDelta, 1,
                                    "the loupe's debounced edit render did not start")
        XCTAssertGreaterThanOrEqual(editRenderDelta, 1,
                                    "the loupe's debounced edit render did not reach the canvas")
        XCTAssertEqual(loupe.lastFrame?.editRevision, targetRevision)
        XCTAssertEqual(loupe.lastFrame?.edit.light.exposure ?? .nan,
                       session.edit.light.exposure, accuracy: 1e-9,
                       "the landed frame is not the last edit")
    }

    // MARK: - ② notice / top-bar updates are idempotent

    func testRepeatedIdenticalNoticeAndTopBarUpdatesDoNotInvalidateLayout() {
        let root = WorkspaceRootView(session: CatalogSession())
        root.frame = NSRect(x: 0, y: 0, width: 1600, height: 1000)
        root.layoutSubtreeIfNeeded()
        root.topBar.layoutSubtreeIfNeeded()
        pump(0.05)

        // nil → nil: already hidden and empty; ten repeats must cost nothing.
        let passesBefore = root.workspaceLayoutPassCountForTesting
        let noticeBefore = root.forwardCompatNoticeLayoutInvalidationCountForTesting
        for _ in 0..<10 { root.showForwardCompatNotice(nil) }
        XCTAssertFalse(root.needsLayout, "repeating the nil notice invalidated layout")
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.workspaceLayoutPassCountForTesting, passesBefore)
        XCTAssertEqual(root.forwardCompatNoticeLayoutInvalidationCountForTesting, noticeBefore)

        // 14 → 14: the first call applies, the repeats are no-ops.
        root.showForwardCompatNotice(14)
        XCTAssertTrue(root.needsLayout, "showing the notice must invalidate once")
        root.layoutSubtreeIfNeeded()
        let passesAfterShow = root.workspaceLayoutPassCountForTesting
        let noticeAfterShow = root.forwardCompatNoticeLayoutInvalidationCountForTesting
        for _ in 0..<10 { root.showForwardCompatNotice(14) }
        XCTAssertFalse(root.needsLayout, "repeating the same notice invalidated layout")
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.workspaceLayoutPassCountForTesting, passesAfterShow)
        XCTAssertEqual(root.forwardCompatNoticeLayoutInvalidationCountForTesting, noticeAfterShow)
        XCTAssertEqual(root.forwardCompatNotice.stringValue,
                       ForwardCompatNotice.text(for: 14))
        XCTAssertFalse(root.forwardCompatNotice.isHidden)

        // Same top-bar state ten times: the first observation already applied it.
        root.layoutSubtreeIfNeeded()
        root.topBar.layoutSubtreeIfNeeded()
        let topBarBefore = root.topBar.updateLayoutRequestCountForTesting
        for _ in 0..<10 { root.updateTopBar() }
        XCTAssertFalse(root.topBar.needsLayout, "unchanged top-bar update invalidated layout")
        root.topBar.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.topBar.updateLayoutRequestCountForTesting, topBarBefore)
    }

    // MARK: - ③ positive gate: photo / mode switches still request a scheduled render

    func testSwitchingPhotoOrModuleStillRequestsScheduledRender() throws {
        let library = try makeLibrary(syntheticCount: 2)
        let session = CatalogSession()
        try session.open(library.package)
        session.selectOnly(library.assets[0].id)

        let root = WorkspaceRootView(session: session)
        root.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        root.layoutSubtreeIfNeeded()
        pump(0.05)

        // grid → loupe is a real module switch: the loupe install requests one scheduled render.
        let beforeInstall = root.moduleScheduleRenderRequestCountForTesting
        session.mode = .loupe
        root.showModule(for: .loupe)
        XCTAssertGreaterThan(root.moduleScheduleRenderRequestCountForTesting, beforeInstall,
                             "installing the loupe did not request a scheduled render")
        pump(0.1)
        let afterInstall = root.moduleScheduleRenderRequestCountForTesting

        // Asking for the same module with the same photo is a no-op.
        root.showModule(for: .loupe)
        XCTAssertEqual(root.moduleScheduleRenderRequestCountForTesting, afterInstall,
                       "a redundant showModule(.loupe) re-requested a scheduled render")

        // Switching photo (loadedEditAssetID moves through the observation bridge) must request one.
        let beforePhoto = root.moduleScheduleRenderRequestCountForTesting
        session.activate(library.assets[1].id)
        XCTAssertTrue(waitFor(2) {
            root.moduleScheduleRenderRequestCountForTesting > beforePhoto
        }, "switching photo did not request a scheduled render")
        XCTAssertTrue(root.moduleScheduleRenderRequestCountForTesting > beforePhoto)

        // loupe → grid → loupe: the module target changes on the way back, so a render is requested.
        session.mode = .grid
        root.showModule(for: .grid)
        pump(0.1)
        let beforeModeSwitch = root.moduleScheduleRenderRequestCountForTesting
        session.mode = .loupe
        XCTAssertTrue(waitFor(2) {
            root.moduleScheduleRenderRequestCountForTesting > beforeModeSwitch
        }, "returning to the loupe did not request a scheduled render")
        XCTAssertTrue(root.moduleScheduleRenderRequestCountForTesting > beforeModeSwitch)
    }
}
