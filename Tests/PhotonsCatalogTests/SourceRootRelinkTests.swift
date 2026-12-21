import Foundation
import GRDB
import PhotonsCore
import XCTest
@testable import PhotonsCatalog

final class SourceRootRelinkTests: XCTestCase {
    private let fm = FileManager.default
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var library: URL { directory.appendingPathComponent("Test.photonslibrary") }
    private var source: URL { directory.appendingPathComponent("Photos", isDirectory: true) }
    private var moved: URL { directory.appendingPathComponent("New Photos", isDirectory: true) }
    private var catalog: Catalog!
    private var root: SourceRoot!

    override func setUpWithError() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/small-rggb.dng")
        try fm.createDirectory(at: source.appendingPathComponent("day"), withIntermediateDirectories: true)
        for path in ["day/a.dng", "b.dng"] {
            try fm.copyItem(at: fixture, to: source.appendingPathComponent(path))
        }
        catalog = try Catalog.create(at: library)
        let result = try ImportService(catalog: catalog).run(sources: [source], options: .init(skipDuplicates: false))
        XCTAssertEqual(result.added, 2)
        root = try XCTUnwrap(catalog.roots().first)
        // A copy has a new file identity. The old bookmark cannot follow it as it could a rename.
        try fm.copyItem(at: source, to: moved)
    }

    override func tearDownWithError() throws {
        catalog = nil
        try? fm.removeItem(at: directory)
    }

    func testRelinkAcrossVolumesKeepsIndependentEditsAndBookmarkOnReopen() throws {
        let testVolume = ProcessInfo.processInfo.environment["PHOTONS_TEST_RELINK_VOLUME"]
        let moved = testVolume.map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        } ?? self.moved
        if testVolume != nil {
            try fm.copyItem(at: source, to: moved)
            addTeardownBlock { try FileManager.default.removeItem(at: moved) }
            XCTAssertNotEqual(try moved.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString, root.volumeUuid)
        }
        let photo = try XCTUnwrap(catalog.assets().first { $0.relPath == "day/a.dng" })
        let copy = try ImportService(catalog: catalog).run(sources: [source.appendingPathComponent(photo.relPath)],
                                                           options: .init(skipDuplicates: false))
        let secondID = try XCTUnwrap(copy.addedAssetIDs.first)
        var edit = EditModel.neutral
        edit.light.exposure = 1.25
        _ = try catalog.appendDevelop(edit, label: "Exposure", forAsset: photo.id)
        try catalog.setRating(5, forAsset: photo.id)
        let album = try catalog.createAlbum(named: "Favorites")
        _ = try catalog.addAssets([photo.id], toAlbum: album.id)

        // Simulate the old drive's UUID without mounting or ejecting a real disk.
        let oldVolume = UUID().uuidString
        try catalog.dbQueue.write { db in
            try db.execute(sql: "UPDATE source_roots SET volume_uuid = ?", arguments: [oldVolume])
        }
        try catalog.volumeDidUnmount(at: source)
        XCTAssertThrowsError(try catalog.reconnectSourceRoot(id: root.id)) {
            XCTAssertEqual($0 as? SourceConnectionError, .differentVolume)
        }
        try fm.removeItem(at: source)
        let updated = try catalog.prepareSourceRelink(id: root.id, to: moved).apply()
        XCTAssertEqual(updated.id, root.id)
        XCTAssertEqual(updated.status, .online)
        XCTAssertEqual(updated.displayName, moved.lastPathComponent)
        XCTAssertEqual(URL(fileURLWithPath: updated.pathHint).resolvingSymlinksInPath().path,
                       moved.resolvingSymlinksInPath().path)
        XCTAssertEqual(try catalog.folderURL(rootID: root.id).resolvingSymlinksInPath(),
                       moved.resolvingSymlinksInPath())
        XCTAssertEqual(updated.volumeUuid, try moved.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)
        XCTAssertNotNil(updated.bookmark)
        XCTAssertNotEqual(updated.bookmark, root.bookmark)
        XCTAssertEqual(try catalog.root(id: root.id), updated)

        catalog = nil
        let reopened = try Catalog.open(at: library)
        XCTAssertEqual(try reopened.roots().map(\.id), [root.id])
        XCTAssertEqual(try reopened.assets().count, 3)
        for id in [photo.id, secondID] {
            let asset = try XCTUnwrap(reopened.asset(id: id))
            XCTAssertEqual(asset.sourceRootId, root.id)
            XCTAssertEqual(asset.relPath, photo.relPath)
            XCTAssertEqual(asset.contentHash, photo.contentHash)
            XCTAssertEqual(try reopened.fileURL(for: asset).resolvingSymlinksInPath(),
                           moved.appendingPathComponent(photo.relPath).resolvingSymlinksInPath())
        }
        XCTAssertEqual(try reopened.historyRows(forAsset: photo.id).map(\.edit.light.exposure), [0, 1.25])
        XCTAssertEqual(try reopened.develop(forAsset: secondID).light.exposure, 0)
        XCTAssertEqual(try reopened.asset(id: photo.id)?.rating, 5)
        XCTAssertEqual(try reopened.albumAssetIDs(album.id), [photo.id])
    }

    func testPartialMoveRefreshesBothMissingFlagsWithoutReconnectingOtherRoots() throws {
        try fm.removeItem(at: source.appendingPathComponent("day/a.dng"))
        try fm.removeItem(at: moved.appendingPathComponent("b.dng"))
        XCTAssertEqual(try catalog.refreshAvailability().missing, 1)
        let other = directory.appendingPathComponent("Other", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let unrelated = try catalog.ensureRoot(for: other, mode: .reference)
        try catalog.volumeDidUnmount(at: directory)
        _ = try catalog.prepareSourceRelink(id: root.id, to: moved).apply()
        let photos = try catalog.assets()
        XCTAssertEqual(photos.filter(\.isMissing).map(\.relPath), ["b.dng"])
        XCTAssertEqual(photos.count, 2)
        XCTAssertEqual(try catalog.root(id: unrelated.id)?.status, .offline)
    }

    func testWrongFolderOrOneDifferentFileLeavesAllRowsAndOldBookmarkIntact() throws {
        try catalog.volumeDidUnmount(at: source)
        let before = try catalog.roots()
        let photos = try catalog.assets()
        let impostor = moved.appendingPathComponent("b.dng")
        var bytes = try Data(contentsOf: impostor)
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: impostor)
        for wrong in [impostor, moved.appendingPathComponent("day"), moved] {
            XCTAssertThrowsError(try catalog.prepareSourceRelink(id: root.id, to: wrong).apply())
            XCTAssertEqual(try catalog.roots(), before)
            XCTAssertEqual(try catalog.assets(), photos)
            XCTAssertThrowsError(try catalog.folderURL(rootID: root.id))
        }
        XCTAssertEqual(try catalog.reconnectSourceRoot(id: root.id).status, .online)
    }

    func testOnlineSourceAndAlreadyRegisteredDestinationAreRefused() throws {
        XCTAssertThrowsError(try catalog.prepareSourceRelink(id: root.id, to: moved).apply())
        try catalog.volumeDidUnmount(at: source)
        _ = try catalog.ensureRoot(for: moved, mode: .reference)
        let before = try catalog.roots()
        XCTAssertThrowsError(try catalog.prepareSourceRelink(id: root.id, to: moved).apply())
        XCTAssertEqual(try catalog.roots(), before)
    }

    func testReplacementOrReconnectWhileAwaitingConfirmationPreventsCommit() throws {
        try catalog.volumeDidUnmount(at: source)
        try fm.removeItem(at: moved.appendingPathComponent("b.dng"))
        let plan = try catalog.prepareSourceRelink(id: root.id, to: moved)
        XCTAssertEqual(plan.missingCount, 1)
        XCTAssertEqual(try catalog.missingOriginalCount(), 0)
        try fm.moveItem(at: moved, to: directory.appendingPathComponent("Renamed"))
        try fm.copyItem(at: source, to: moved)
        XCTAssertThrowsError(try plan.apply())
        XCTAssertEqual(try catalog.root(id: root.id)?.status, .offline)
        let second = try catalog.prepareSourceRelink(id: root.id, to: moved)
        try catalog.reconnectSourceRoot(id: root.id)
        XCTAssertThrowsError(try second.apply())
        XCTAssertEqual(try catalog.root(id: root.id)?.pathHint, root.pathHint)
    }

    func testManagedAndEmptyRootsAreIneligible() throws {
        try catalog.volumeDidUnmount(at: source)
        try catalog.dbQueue.write { db in try db.execute(sql: "UPDATE source_roots SET management_mode = 'copy'") }
        XCTAssertThrowsError(try catalog.prepareSourceRelink(id: root.id, to: moved).apply())
        try catalog.dbQueue.write { db in
            try db.execute(sql: "UPDATE source_roots SET management_mode = 'reference'")
            try db.execute(sql: "UPDATE assets SET deleted = 1")
        }
        XCTAssertThrowsError(try catalog.prepareSourceRelink(id: root.id, to: moved).apply())
        XCTAssertEqual(try catalog.root(id: root.id)?.status, .offline)
    }

    func testCancellationAndEscapingSymlinkKeepOldLocation() throws {
        try catalog.volumeDidUnmount(at: source)
        let before = try catalog.roots()
        let progress = Progress(totalUnitCount: -1)
        progress.cancel()
        XCTAssertThrowsError(try catalog.prepareSourceRelink(id: root.id, to: moved, progress: progress).apply()) {
            XCTAssertTrue($0 is CancellationError)
        }
        let link = moved.appendingPathComponent("b.dng")
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: source.appendingPathComponent("b.dng"))
        XCTAssertThrowsError(try catalog.prepareSourceRelink(id: root.id, to: moved).apply())
        XCTAssertEqual(try catalog.roots(), before)
    }

    func testOfflineLightroomOriginalNeedsExplicitConsentBeforeEstablishingIdentity() throws {
        try catalog.volumeDidUnmount(at: source)
        try catalog.dbQueue.write { db in
            try db.execute(sql: "UPDATE assets SET content_hash='lr-pending-test', missing=1 WHERE rel_path='b.dng'")
        }
        let plan = try catalog.prepareSourceRelink(id: root.id, to: moved)
        XCTAssertEqual(plan.unverifiedCount, 1)
        XCTAssertEqual(try catalog.missingOriginalCount(rootID: root.id), 1)
        XCTAssertEqual(try catalog.root(id: root.id)?.status, .offline)
        try plan.apply()
        XCTAssertEqual(try catalog.missingOriginalCount(), 0)
        let expected = try FileHasher.sha256(of: moved.appendingPathComponent("b.dng"))
        XCTAssertEqual(try catalog.assets().first { $0.relPath == "b.dng" }?.contentHash, expected)
    }
}
