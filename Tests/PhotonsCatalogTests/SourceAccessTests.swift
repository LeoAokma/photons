import XCTest
import GRDB
@testable import PhotonsCatalog

final class SourceAccessTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("source-access-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    func testCloseDropsFolderAndFileGrantsWithoutForgettingTheFolder() throws {
        let package = directory.appendingPathComponent("Test.photonslibrary")
        let photos = directory.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let file = photos.appendingPathComponent("one.jpg")
        try Data([1]).write(to: file)
        let catalog = try Catalog.create(at: package)
        let root = try catalog.ensureRoot(for: photos, mode: .reference)
        var individual = root
        individual.bookmark = nil
        weak var folderGrant = catalog.sourceAccess[root.id]
        weak var fileGrant = catalog.fileGrant(for: file, in: individual, retain: true)
        XCTAssertNotNil(folderGrant)
        XCTAssertNotNil(fileGrant)
        try catalog.close()
        try catalog.close()
        XCTAssertNil(folderGrant)
        XCTAssertNil(fileGrant)
        XCTAssertThrowsError(try catalog.roots())
        catalog.retainSourceAccess(root)
        _ = catalog.fileGrant(for: file, in: individual, retain: true)
        XCTAssertTrue(catalog.sourceAccess.isEmpty)
        let reopened = try Catalog.open(at: package)
        let restored = try XCTUnwrap(reopened.root(id: root.id))
        XCTAssertEqual(restored.status, .online)
        XCTAssertNotNil(restored.bookmark)
        XCTAssertNotNil(reopened.sourceAccess[root.id])
    }

    func testRootBookmarkFollowsRenamedFolderOnReopen() throws {
        let library = directory.appendingPathComponent("Test.photonslibrary")
        let photos = directory.appendingPathComponent("Photos")
        let moved = directory.appendingPathComponent("Renamed Photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        var catalog: Catalog? = try Catalog.create(at: library)
        let root = try catalog!.ensureRoot(for: photos, mode: .reference)
        XCTAssertNotNil(root.bookmark)
        catalog = nil
        try FileManager.default.moveItem(at: photos, to: moved)
        let reopened = try Catalog.open(at: library)
        let restored = try XCTUnwrap(reopened.root(id: root.id))
        XCTAssertEqual(URL(fileURLWithPath: restored.pathHint).resolvingSymlinksInPath(), moved.resolvingSymlinksInPath())
        XCTAssertEqual(try reopened.roots().count, 1)
    }

    func testFolderSelectionUpgradesLegacyRootWithoutReimport() throws {
        let catalog = try Catalog.create(at: directory.appendingPathComponent("Test.photonslibrary"))
        let photos = directory.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let root = try catalog.ensureRoot(for: photos, mode: .reference)
        try catalog.dbQueue.write { db in
            try db.execute(sql: "UPDATE source_roots SET bookmark = NULL WHERE id = ?", arguments: [root.id])
        }
        try catalog.authorizeSourceFolder(photos)
        XCTAssertNotNil(try catalog.root(id: root.id)?.bookmark)
        XCTAssertEqual(try catalog.roots().map(\.id), [root.id])
    }

    func testOfflineFolderKeepsItsRootAndBookmark() throws {
        let library = directory.appendingPathComponent("Test.photonslibrary")
        let photos = directory.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        var catalog: Catalog? = try Catalog.create(at: library)
        let root = try catalog!.ensureRoot(for: photos, mode: .reference)
        catalog = nil
        try FileManager.default.removeItem(at: photos)
        let reopened = try Catalog.open(at: library)
        let restored = try XCTUnwrap(reopened.root(id: root.id))
        XCTAssertEqual(restored.bookmark, root.bookmark)
        XCTAssertEqual(try reopened.refreshRootStatus().first?.status, .offline)
    }
}

extension SourceAccessTests {
    func testReconnectRejectsSamePathOnAnotherVolumeAndPreservesBookmark() throws {
        let library = directory.appendingPathComponent("Test.photonslibrary")
        let photos = directory.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let catalog = try Catalog.create(at: library)
        let root = try catalog.ensureRoot(for: photos, mode: .reference)
        try catalog.dbQueue.write { db in
            try db.execute(sql: "UPDATE source_roots SET volume_uuid=? WHERE id=?", arguments: [UUID().uuidString, root.id])
        }
        XCTAssertEqual(try catalog.refreshRootStatus().first?.status, .offline)
        XCTAssertThrowsError(try catalog.reconnectSourceRoot(id: root.id)) {
            XCTAssertEqual($0 as? SourceConnectionError, .differentVolume)
        }
        XCTAssertThrowsError(try catalog.ensureRoot(for: photos, mode: .reference))
        let reopened = try Catalog.open(at: library)
        XCTAssertEqual(try reopened.root(id: root.id)?.status, .offline)
        XCTAssertEqual(try reopened.root(id: root.id)?.bookmark, root.bookmark)
    }

    func testReconnectRecoversRenamedDirectoryByBookmark() throws {
        let catalog = try Catalog.create(at: directory.appendingPathComponent("Test.photonslibrary"))
        let photos = directory.appendingPathComponent("Photos", isDirectory: true)
        let moved = directory.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let root = try catalog.ensureRoot(for: photos, mode: .reference)
        try FileManager.default.moveItem(at: photos, to: moved)
        XCTAssertEqual(try catalog.refreshRootStatus(reconnectOffline: false).first?.status, .offline)
        let restored = try catalog.reconnectSourceRoot(id: root.id)
        XCTAssertEqual(restored.status, .online)
        XCTAssertEqual(try catalog.folderURL(rootID: root.id).resolvingSymlinksInPath(), moved.resolvingSymlinksInPath())
        XCTAssertEqual(try catalog.roots().count, 1)
    }

    func testReconnectFileOnlyRootAfterFailedAttempt() throws {
        let catalog = try Catalog.create(at: directory.appendingPathComponent("Test.photonslibrary"))
        let photos = directory.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let root = try catalog.ensureRoot(for: photos, mode: .reference)
        try catalog.dbQueue.write { db in
            try db.execute(sql: "UPDATE source_roots SET bookmark=NULL WHERE id=?", arguments: [root.id])
        }
        try catalog.volumeDidUnmount(at: photos)
        try FileManager.default.removeItem(at: photos)
        XCTAssertThrowsError(try catalog.reconnectSourceRoot(id: root.id))
        XCTAssertEqual(try catalog.root(id: root.id)?.status, .offline)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        XCTAssertEqual(try catalog.reconnectSourceRoot(id: root.id).status, .online)
    }
}
