import XCTest
import GRDB
import PhotonsCore
@testable import PhotonsCatalog

final class LibraryMergeTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func package(_ name: String) -> URL { folder.appendingPathComponent(name + ".photonslibrary") }

    private func library(_ name: String, copy: Bool = false) throws -> Catalog {
        let catalog = try Catalog.create(at: package(name))
        let root = SourceRoot(displayName: "Shoot", pathHint: folder.path, managementMode: copy ? .copy : .reference)
        try catalog.dbQueue.write { try root.insert($0) }
        return catalog
    }

    @discardableResult
    private func add(_ catalog: Catalog, _ filename: String, bytes: String = "photo",
                     id: String = UUID().uuidString, exposure: Double = 0) throws -> String {
        let root = try XCTUnwrap(catalog.roots().first)
        let url = (root.managementMode == .copy ? catalog.layout.originalsURL : folder).appendingPathComponent(filename)
        let data = Data(bytes.utf8)
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url) }
        let asset = Asset(id: id, sourceRootId: root.id, relPath: filename, filename: filename, ext: "dng",
                          kind: .raw, size: data.count, mtime: 0, contentHash: try FileHasher.sha256(of: url), historyEnd: 1)
        try catalog.dbQueue.write { db in
            try asset.insert(db)
            try AssetMetadata(assetId: id, iso: 64).insert(db)
            try AssetHistory(assetId: id, seq: 1, developJson: "{}", label: "import", createdAt: ISO8601.now()).insert(db)
        }
        if exposure != 0 {
            var edit = EditModel.neutral
            edit.light.exposure = exposure
            try catalog.appendDevelop(edit, label: "Exposure", forAsset: id)
        }
        return id
    }

    func testSaveAsPreservesConflictingEditsAndUndoAfterIDCollision() throws {
        let a = try library("A"), b = try library("B"), c = try library("C")
        let id = try add(a, "first.dng", exposure: -1)
        try add(b, "renamed.dng", id: id, exposure: 1)
        try add(c, "third.dng", exposure: 2)
        let sources = [a, b, c].map(\.layout.packageURL)
        for catalog in [a, b, c] { try catalog.dbQueue.close() }
        let databases = sources.map { LibraryLayout(packageURL: $0).databaseURL }
        let before = try databases.map { try Data(contentsOf: $0) }
        let plan = try LibraryMerge.prepare(sources: sources)
        XCTAssertEqual(plan.conflictCount, 1)
        XCTAssertNil(try plan.commit(to: package("New")))
        XCTAssertEqual(try databases.map { try Data(contentsOf: $0) }, before)
        let merged = try Catalog.open(at: package("New"))
        let rows = try merged.assets()
        XCTAssertEqual(Set(rows.map(\.id)).count, 3)
        let exposures = try rows.map { asset -> Double in
            let value = try merged.develop(forAsset: asset.id).light.exposure
            XCTAssertEqual(try merged.historyRows(forAsset: asset.id).map(\.edit.light.exposure), [0, value])
            XCTAssertEqual(try merged.metadata(assetId: asset.id)?.iso, 64)
            return value
        }
        XCTAssertEqual(exposures.sorted(), [-1, 1, 2])
    }

    func testDedupeAcrossLibrariesKeepsIntentionalCopiesAndAlbumMembership() throws {
        let a = try library("A"), b = try library("B")
        try add(a, "photo.dng")
        try add(a, "photo.dng")
        let other = try add(b, "photo.dng")
        let album = try b.createAlbum(named: "Picks")
        try b.addAssets([other], toAlbum: album.id)
        let plan = try LibraryMerge.prepare(sources: [package("A"), package("B")])
        XCTAssertEqual(plan.duplicateCount, 1)
        XCTAssertEqual(plan.conflictCount, 0)
        _ = try plan.commit(to: package("New"))
        let merged = try Catalog.open(at: package("New"))
        let picks = try XCTUnwrap(merged.album(named: "Picks"))
        XCTAssertEqual(try merged.albumAssetCount(picks.id), 1)
        XCTAssertEqual(try merged.assets().count, 2)
    }

    func testInPlaceBacksUpLiveDatabaseAndTransfersOwnedOriginalsWithStack() throws {
        let target = try library("Keep", copy: true), incoming = try library("Incoming", copy: true)
        let old = try add(target, "same.dng", bytes: "old")
        let top = try add(incoming, "same.dng", bytes: "new")
        let next = try add(incoming, "next.dng", bytes: "next")
        try incoming.makeStack(assetIDs: [top, next])
        let original = CaptureAnnotation(assetID: top)
        var annotation = original
        annotation.shiftXMM = 7
        try incoming.saveCaptureAnnotation(annotation, replacing: original)
        try incoming.dbQueue.write { db in
            try db.execute(sql: "INSERT INTO keywords(id,name) VALUES('k','Sky')")
            try db.execute(sql: "INSERT INTO photo_keywords VALUES(?,'k')", arguments: [top])
        }
        let plan = try LibraryMerge.prepare(sources: [package("Incoming"), package("Keep")], replacing: package("Keep"))
        let backup = try XCTUnwrap(plan.commit(to: package("Keep"), current: target))
        let snapshot = try DatabaseQueue(path: backup.path)
        XCTAssertEqual(try snapshot.read { try Asset.fetchAll($0).map(\.id) }, [old])
        XCTAssertEqual(try target.assets().count, 2)
        try target.dbQueue.close()
        let reopened = try Catalog.open(at: package("Keep"))
        let originalRow = try XCTUnwrap(reopened.asset(id: old))
        let imported = try XCTUnwrap(reopened.assets().first { $0.id != old })
        let stack = try XCTUnwrap(imported.stackId)
        XCTAssertEqual(try reopened.stackSummary(stackID: stack)?.count, 2)
        XCTAssertEqual(try reopened.captureAnnotation(for: imported.id).shiftXMM, 7)
        XCTAssertEqual(try reopened.keywords(assetId: imported.id), ["Sky"])
        let file = try reopened.fileURL(for: imported)
        XCTAssertTrue(file.standardizedFileURL.path.hasPrefix(reopened.layout.originalsURL.standardizedFileURL.path + "/"))
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
        XCTAssertEqual(try Data(contentsOf: reopened.fileURL(for: originalRow)), Data("old".utf8))
        XCTAssertEqual(try reopened.integrityCheck(), "ok")
    }

    func testConflictAlbumExposesHiddenVersionsAndRechecksLiveTarget() throws {
        let a = try library("A"), b = try library("B")
        let top = try add(a, "cover.dng", bytes: "cover")
        let id = try add(a, "shared.dng", exposure: 1)
        try a.makeStack(assetIDs: [top, id])
        try add(b, "shared.dng", exposure: 2)
        let urls = [package("A"), package("B")]
        let stale = try LibraryMerge.prepare(sources: urls, replacing: urls[0])
        var edit = EditModel.neutral
        edit.light.exposure = -2
        try a.appendDevelop(edit, label: "Exposure", forAsset: id)
        XCTAssertThrowsError(try stale.commit(to: urls[0], current: a))
        XCTAssertEqual(try a.develop(forAsset: id).light.exposure, -2)
        let plan = try LibraryMerge.prepare(sources: urls, replacing: urls[0])
        try plan.commit(to: urls[0], current: a)
        let album = try XCTUnwrap(a.album(named: XCTUnwrap(plan.conflictAlbumName)))
        let edits = try a.assets(AssetFilter(albumIds: [album.id]))
        XCTAssertEqual(try edits.map { try a.develop(forAsset: $0.id).light.exposure }.sorted(), [-2, 2])
        XCTAssertEqual(try a.assets().count, 2)
        XCTAssertNotNil(try a.asset(id: id)?.stackId)
    }

    func testMissingReferenceCannotDiscardAUsableManagedOriginal() throws {
        let a = try library("A"), b = try library("B", copy: true)
        let first = try add(a, "photo.dng")
        try add(b, "same.dng")
        try FileManager.default.removeItem(at: a.fileURL(for: XCTUnwrap(a.asset(id: first))))
        let plan = try LibraryMerge.prepare(sources: [package("A"), package("B")])
        XCTAssertEqual(plan.conflictCount, 0)
        try plan.commit(to: package("New"))
        let merged = try Catalog.open(at: package("New"))
        let urls = try merged.assets().map { try merged.fileURL(for: $0) }
        XCTAssertTrue(urls.contains { FileManager.default.isReadableFile(atPath: $0.path) })
    }

    func testCancellationAndWriteFailureCannotPartiallyMergeLiveCatalog() throws {
        let a = try library("A"), b = try library("B", copy: true)
        let old = try add(a, "original.dng")
        try add(b, "one.dng", bytes: "one")
        try add(b, "two.dng", bytes: "two")
        let urls = [package("A"), package("B")]
        let plan = try LibraryMerge.prepare(sources: urls, replacing: urls[0])
        XCTAssertThrowsError(try plan.commit(to: urls[0], current: a) { done, _ in
            if done > 0 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try a.assets().map(\.id), [old])
        try a.dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_second BEFORE INSERT ON assets WHEN (SELECT count(*) FROM assets) > 1
                BEGIN SELECT RAISE(ABORT, 'stop merge'); END
                """)
        }
        let retry = try LibraryMerge.prepare(sources: urls, replacing: urls[0])
        XCTAssertThrowsError(try retry.commit(to: urls[0], current: a))
        XCTAssertEqual(try a.assets().map(\.id), [old])
        XCTAssertEqual(try a.roots().count, 1)
        XCTAssertEqual(try a.verify().unreferencedFiles, 0)
    }
}
