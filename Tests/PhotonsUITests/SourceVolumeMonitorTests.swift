import AppKit
import XCTest
import PhotonsCatalog
@testable import PhotonsUI

@MainActor
final class SourceVolumeMonitorTests: XCTestCase {
    func testRelinkChangesLocationWhileKeepingSelectionAndOtherOfflineFolders() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let old = tmp.appendingPathComponent("Camera", isDirectory: true)
        let new = tmp.appendingPathComponent("Backup", isDirectory: true)
        let other = tmp.appendingPathComponent("Other", isDirectory: true)
        let library = tmp.appendingPathComponent("Test.photonslibrary")
        try fm.createDirectory(at: old.appendingPathComponent("Day"), withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/small-rggb.dng")
        try fm.copyItem(at: fixture, to: old.appendingPathComponent("Day/image.dng"))
        try fm.copyItem(at: fixture, to: old.appendingPathComponent("extra.dng"))
        let catalog = try Catalog.create(at: library)
        defer { try? fm.removeItem(at: catalog.layout.cacheDirectory) }
        _ = try ImportService(catalog: catalog).run(sources: [old], options: ImportOptions(skipDuplicates: false))
        let id = try XCTUnwrap(catalog.roots().first?.id)
        let sibling = try catalog.ensureRoot(for: other, mode: .reference)
        let session = CatalogSession(remembersRecentLibrary: false)
        try session.open(library)
        defer { try? session.closeForDiskRelease() }
        session.selectFolder(rootID: id, path: "Day")
        let selected = session.selectedFolders
        let anchor = try XCTUnwrap(session.anchorID)
        try fm.copyItem(at: old, to: new)
        try fm.removeItem(at: old)
        try session.catalogForTransfer().volumeDidUnmount(at: tmp)
        session.reload()
        XCTAssertTrue(session.anchorSourceOffline)
        let before = session.sourceConnectionRevision
        let offline = try XCTUnwrap(session.roots.first { $0.id == id })
        try fm.removeItem(at: new.appendingPathComponent("extra.dng"))
        do {
            try await session.relinkSourceRoot(id: id, to: new, progress: Progress(totalUnitCount: -1)) { plan in
                XCTAssertEqual(plan.missingCount, 1)
                return false
            }
            XCTFail("Declining a partial relink should keep the old root")
        } catch is CancellationError {}
        XCTAssertTrue(session.anchorSourceOffline)
        XCTAssertEqual(try catalog.root(id: id), offline)
        try fm.copyItem(at: fixture, to: new.appendingPathComponent("extra.dng"))
        let window = TestWindows.make(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        await BrowserPaneController.relink(offline, to: new, in: session, window: window)
        XCTAssertNil(session.lastAvailabilityError)
        XCTAssertEqual(session.lastAvailability?.missing, 0)
        XCTAssertEqual(session.sourceConnectionRevision, before + 1)
        XCTAssertEqual(session.anchorID, anchor)
        XCTAssertEqual(session.selectedFolders, selected)
        XCTAssertEqual(session.roots.first { $0.id == id }?.displayName, "Backup")
        XCTAssertEqual(session.roots.first { $0.id == sibling.id }?.status, .offline)
        XCTAssertEqual(session.lastAvailability?.offlineRoots, 1)
        XCTAssertEqual(session.currentPhotoURL?.resolvingSymlinksInPath(),
                       new.appendingPathComponent("Day/image.dng").resolvingSymlinksInPath())
    }

    func testFinderUnmountKeepsSelectionUntilExplicitReconnect() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let drive = tmp.appendingPathComponent("External", isDirectory: true)
        let folder = drive.appendingPathComponent("M10P", isDirectory: true)
        let package = tmp.appendingPathComponent("Test.photonslibrary")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("image.dng")
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/small-rggb.dng")
        try FileManager.default.copyItem(at: fixture, to: file)
        let catalog = try Catalog.create(at: package)
        _ = try ImportService(catalog: catalog).run(sources: [folder], options: ImportOptions())
        let session = CatalogSession(remembersRecentLibrary: false)
        try session.open(package)
        let id = try XCTUnwrap(session.roots.first?.id)
        session.selectFolder(rootID: id, path: "")
        let photo = try XCTUnwrap(session.anchorAsset)
        session.mode = .loupe
        let initial = session.sourceConnectionRevision
        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.didUnmountNotification, object: nil,
                    userInfo: [NSWorkspace.volumeURLUserInfoKey: drive])
        for _ in 0..<100 where !session.anchorSourceOffline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(session.anchorSourceOffline)
        XCTAssertEqual(session.sourceConnectionRevision, initial + 1)
        XCTAssertEqual(session.anchorID, photo.id)
        XCTAssertEqual(session.selectedRootID, id)
        XCTAssertEqual(session.assets, [photo])
        XCTAssertNil(session.currentPhotoURL)
        XCTAssertEqual(session.lastAvailability?.offlineRoots, 1)
        center.post(name: NSWorkspace.didMountNotification, object: nil,
                    userInfo: [NSWorkspace.volumeURLUserInfoKey: drive])
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(session.anchorSourceOffline)
        let error: Error? = await withCheckedContinuation { continuation in
            session.reconnectSourceRoot(id: id) { continuation.resume(returning: $0) }
        }
        XCTAssertNil(error)
        XCTAssertEqual(session.sourceConnectionRevision, initial + 2)
        XCTAssertEqual(session.selectedRootID, id)
        XCTAssertEqual(session.anchorID, photo.id)
        XCTAssertEqual(session.lastAvailability?.offlineRoots, 0)
        XCTAssertEqual(session.currentPhotoURL?.resolvingSymlinksInPath(), file.resolvingSymlinksInPath())
    }

    func testWakeDetectsUnplugAndRetryFailurePreservesRoot() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let folder = tmp.appendingPathComponent("M10P", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let catalog = try Catalog.create(at: tmp.appendingPathComponent("Test.photonslibrary"))
        let original = try catalog.ensureRoot(for: folder, mode: .reference)
        let workspace = NotificationCenter()
        let off = expectation(description: "Wake detected loss")
        var changes = 0
        let monitor = SourceVolumeMonitor(catalog: catalog, workspace: workspace, application: NotificationCenter()) { _ in
            changes += 1
            if changes == 1 { off.fulfill() }
        }
        try FileManager.default.removeItem(at: folder)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        await fulfillment(of: [off], timeout: 3)
        XCTAssertEqual(try catalog.root(id: original.id)?.status, .offline)
        let error: Error? = await withCheckedContinuation { continuation in
            monitor.reconnect(original.id) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(error as? SourceConnectionError, .unavailable)
        XCTAssertEqual(try catalog.root(id: original.id)?.bookmark, original.bookmark)
        XCTAssertEqual(try catalog.roots().count, 1)
        XCTAssertEqual(changes, 2)
    }
}
