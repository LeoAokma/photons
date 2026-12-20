#if os(macOS)
import XCTest
import AppKit
import PhotonsCatalog
import PhotonsCore
@testable import PhotonsUI

@MainActor
final class LibraryPreviewUpgradeTests: XCTestCase {
    private func library(_ count: Int) throws -> Catalog {
        _ = NSApplication.shared
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let catalog = try Catalog.create(at: root.appendingPathComponent("Test.photonslibrary"))
        let cache = catalog.layout.cacheDirectory
        addTeardownBlock {
            try? fm.removeItem(at: cache)
            try? fm.removeItem(at: root)
        }
        let context = try XCTUnwrap(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let files = try (0..<count).map { i in
            let url = root.appendingPathComponent("photo-\(i).jpg")
            context.setFillColor(gray: CGFloat(i) / CGFloat(count), alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
            let data = try XCTUnwrap(ThumbnailJPEG.encode(XCTUnwrap(context.makeImage())))
            try data.write(to: url)
            return url
        }
        _ = try ImportService(catalog: catalog).run(sources: files, options: .init(mode: .reference))
        XCTAssertEqual(try catalog.previewAssetIDs().count, count)
        return catalog
    }

    private func waitForUpgrade(_ session: CatalogSession, complete: Bool = true) async throws -> ThumbnailCache {
        let job = try XCTUnwrap(session.previewUpgrade)
        let cache = try XCTUnwrap(session.thumbnailCache)
        let deadline = Date().addingTimeInterval(30)
        while job.task.active && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(job.task.state, .finished, job.task.message)
        XCTAssertEqual(cache.needsPreviewUpgrade, !complete)
        return cache
    }

    func testRebuildsAllStackMembersOncePerBuildWithoutChangingRecords() async throws {
        let catalog = try library(3)
        let ids = try catalog.previewAssetIDs()
        let stack = try XCTUnwrap(catalog.makeStack(assetIDs: ids))
        let album = try catalog.createAlbum(named: "Proof")
        _ = try catalog.addAssets([ids[1]], toAlbum: album.id)
        try catalog.setRating(4, forAsset: ids[1])
        var edit = EditModel.neutral
        edit.light.exposure = 0.5
        try catalog.appendDevelop(edit, label: "Exposure", forAsset: ids[2])
        let keys = try ids.map { ThumbnailProvider.browserKey(for: try XCTUnwrap(catalog.asset(id: $0))) }
        let legacy = try ThumbnailCache(layout: catalog.layout)
        let oldSource = try catalog.fileURL(for: XCTUnwrap(catalog.asset(id: ids[1])))
        try legacy.store(Data(contentsOf: oldSource), for: keys[0])
        let session = CatalogSession(remembersRecentLibrary: false)
        var previous = legacy
        for build in ["0.4.5-1", "0.4.5-2", "0.4.6-1"] {
            session.previewBuild = build
            try session.open(catalog.layout.packageURL)
            let cache = try await waitForUpgrade(session)
            for key in keys {
                XCTAssertNotNil(cache.image(for: key))
                XCTAssertFalse(previous.exists(key))
            }
            try session.open(catalog.layout.packageURL)
            XCTAssertNil(session.previewUpgrade)
            previous = cache
        }
        XCTAssertEqual(try catalog.stackSummary(stackID: stack.id), stack)
        XCTAssertEqual(try catalog.albumAssetIDs(album.id), [ids[1]])
        XCTAssertEqual(try catalog.asset(id: ids[1])?.rating, 4)
        XCTAssertEqual(try catalog.develop(forAsset: ids[2]).light.exposure, 0.5)
    }

    func testSwitchCancelAndClearLeaveInterruptedLibraryPending() async throws {
        let a = try library(2), b = try library(1)
        let session = CatalogSession(remembersRecentLibrary: false)
        session.previewBuild = "0.4.5-2"
        try session.open(a.layout.packageURL)
        let original = try XCTUnwrap(session.previewUpgrade)
        try session.open(b.layout.packageURL)
        XCTAssertEqual(original.task.state, .cancelled)
        _ = try await waitForUpgrade(session)
        try session.open(a.layout.packageURL)
        let second = try XCTUnwrap(session.previewUpgrade)
        second.task.cancel()
        XCTAssertEqual(second.task.state, .cancelled)
        try session.open(a.layout.packageURL)
        let third = try XCTUnwrap(session.previewUpgrade)
        try PreviewCacheStorage.clear(in: a.layout.cacheDirectory)
        let deadline = Date().addingTimeInterval(5)
        while third.task.active && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(third.task.state, .cancelled)
        try session.open(a.layout.packageURL)
        _ = try await waitForUpgrade(session)
        try session.open(b.layout.packageURL)
        XCTAssertNil(session.previewUpgrade)
    }

    func testDecodeFailureDoesNotMarkUpgradeComplete() async throws {
        let catalog = try library(1)
        let original = try catalog.fileURL(for: XCTUnwrap(catalog.assets().first))
        let bytes = try Data(contentsOf: original)
        try Data("invalid jpeg".utf8).write(to: original)
        let session = CatalogSession(remembersRecentLibrary: false)
        session.previewBuild = "0.4.5-2"
        try session.open(catalog.layout.packageURL)
        let failed = try XCTUnwrap(session.previewUpgrade)
        let deadline = Date().addingTimeInterval(10)
        while failed.task.active && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(failed.task.state, .failed)
        XCTAssertTrue(try XCTUnwrap(session.thumbnailCache).needsPreviewUpgrade)
        try bytes.write(to: original)
        try session.open(catalog.layout.packageURL)
        _ = try await waitForUpgrade(session)
    }

    func testExplicitVolumeReconnectResumesPendingUpgradeWithoutRescan() async throws {
        let catalog = try library(1)
        let session = CatalogSession(remembersRecentLibrary: false)
        session.previewBuild = "0.4.5-2"
        try session.open(catalog.layout.packageURL)
        // Disconnect before the queued main-actor job can resolve its first source.
        let live = try session.captureAnnotationCatalog(in: XCTUnwrap(session.libraryURL))
        let asset = try XCTUnwrap(live.assets().first)
        let key = ThumbnailProvider.browserKey(for: asset)
        let root = try XCTUnwrap(session.roots.first { $0.id == asset.sourceRootId })
        try live.volumeDidUnmount(at: URL(fileURLWithPath: root.pathHint, isDirectory: true))
        session.reload()
        XCTAssertTrue(session.isSourceOffline(for: asset))
        XCTAssertFalse(try XCTUnwrap(live.asset(id: asset.id)).isMissing)
        XCTAssertThrowsError(try live.fileURL(for: asset)) { error in
            XCTAssertEqual(error as? SourceConnectionError, .unavailable)
        }
        let cache = try await waitForUpgrade(session, complete: false)
        XCTAssertFalse(cache.exists(key))

        let error: Error? = await withCheckedContinuation { continuation in
            session.reconnectSourceRoot(id: root.id) { continuation.resume(returning: $0) }
        }
        XCTAssertNil(error)
        XCTAssertFalse(session.isSourceOffline(for: asset))
        let deadline = Date().addingTimeInterval(10)
        while cache.needsPreviewUpgrade && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(cache.needsPreviewUpgrade)
        XCTAssertNotNil(cache.image(for: key))
    }

    func testOfflineOriginalIsRetriedWithoutRewritingCompletedFiles() async throws {
        let catalog = try library(2)
        let assets = try catalog.assets()
        let keys = assets.map { ThumbnailProvider.browserKey(for: $0) }
        let url = try catalog.fileURL(for: assets[0])
        let moved = url.appendingPathExtension("away")
        try FileManager.default.moveItem(at: url, to: moved)
        let session = CatalogSession(remembersRecentLibrary: false)
        session.previewBuild = "0.4.5-2"
        try session.open(catalog.layout.packageURL)
        let cache = try await waitForUpgrade(session, complete: false)
        XCTAssertFalse(cache.exists(keys[0]))
        XCTAssertTrue(cache.exists(keys[1]))
        let done = cache.url(for: keys[1])
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: done.path)
        try FileManager.default.moveItem(at: moved, to: url)
        _ = session.refreshAvailability()
        _ = try await waitForUpgrade(session)
        XCTAssertTrue(cache.exists(keys[0]))
        XCTAssertEqual(try done.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date)
    }
}
#endif
