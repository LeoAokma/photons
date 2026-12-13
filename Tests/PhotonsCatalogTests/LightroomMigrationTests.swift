import XCTest
import GRDB
@testable import PhotonsCatalog

final class LightroomMigrationTests: XCTestCase {
    private func fixture() throws -> (source: URL, output: URL, photo: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let photo = root.appendingPathComponent("shoot/original.png")
        let source = root.appendingPathComponent("Travel.lrcat")
        let preview = root.appendingPathComponent("Travel Smart Previews.lrdata/preview.dng")
        addTeardownBlock { try? fm.removeItem(at: root) }
        for file in [photo, preview] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try png.write(to: photo)
        try Data("not an original".utf8).write(to: preview)
        let queue = try DatabaseQueue(path: source.path)
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE AgLibraryRootFolder(id_local INTEGER PRIMARY KEY, absolutePath, name, relativePathFromCatalog);
                CREATE TABLE AgLibraryFolder(id_local INTEGER PRIMARY KEY, rootFolder, pathFromRoot);
                CREATE TABLE AgLibraryFile(id_local INTEGER PRIMARY KEY, folder, baseName, extension, idx_filename, originalFilename, importHash);
                CREATE TABLE Adobe_images(id_local INTEGER PRIMARY KEY, rootFile, masterImage, copyName, fileFormat,
                    fileWidth, fileHeight, captureTime, rating, pick, colorLabels, orientation, developSettingsIDCache);
                CREATE TABLE Adobe_imageDevelopSettings(id_local INTEGER PRIMARY KEY, image, text);
                CREATE TABLE AgLibraryFolderStackImage(id_local INTEGER PRIMARY KEY, image, stack, position, collapsed);
                CREATE TABLE AgLibraryKeyword(id_local INTEGER PRIMARY KEY, name, parent, keywordType);
                CREATE TABLE AgLibraryKeywordImage(id_local INTEGER PRIMARY KEY, image, tag);
                CREATE TABLE AgLibraryCollection(id_local INTEGER PRIMARY KEY, name, parent, systemOnly, creationId);
                CREATE TABLE AgLibraryCollectionImage(id_local INTEGER PRIMARY KEY, collection, image, positionInCollection);
                INSERT INTO AgLibraryRootFolder VALUES(1, ?, 'Travel', NULL);
                INSERT INTO AgLibraryFolder VALUES(2,1,'shoot/'), (3,1,'Travel Smart Previews.lrdata/');
                INSERT INTO AgLibraryFile VALUES
                    (4,2,'original','png','original.png',NULL,NULL), (5,2,'missing','DNG','missing.DNG',NULL,NULL),
                    (6,3,'preview','dng','preview.dng',NULL,NULL), (7,2,'video','mov','video.mov',NULL,NULL);
                INSERT INTO Adobe_images VALUES
                    (10,4,NULL,NULL,'PNG',1,1,'2026-10-03T12:00:00.000',5.0,1.0,'Blue','AB',30),
                    (11,4,10,'Dark','PNG',1,1,NULL,3.0,-1.0,'','AB',31),
                    (12,5,NULL,NULL,'RAW',400,300,NULL,NULL,0.0,'','AB',NULL),
                    (13,6,NULL,NULL,'RAW',400,300,NULL,NULL,0.0,'','AB',NULL),
                    (14,7,NULL,NULL,'VIDEO',400,300,NULL,NULL,0.0,'','AB',NULL);
                INSERT INTO Adobe_imageDevelopSettings VALUES (30,10,'s = { Exposure2012 = 1 }'),(31,11,'s = { Exposure2012 = -1 }');
                INSERT INTO AgLibraryFolderStackImage VALUES (20,10,42,1.0,1),(21,12,42,2.0,1);
                INSERT INTO AgLibraryKeyword VALUES(40,'Night',NULL,NULL);
                INSERT INTO AgLibraryKeywordImage VALUES(41,10,40);
                INSERT INTO AgLibraryCollection VALUES
                    (50,'Trip',52,0.0,'com.adobe.ag.library.collection'),
                    (52,'Travel',NULL,0.0,'com.adobe.ag.library.group'),
                    (53,'Smart',NULL,0.0,'com.adobe.ag.library.smart_collection');
                INSERT INTO AgLibraryCollectionImage VALUES(51,50,11,'a');
                """, arguments: [root.path + "/"])
        }
        try queue.close()
        return (source, root.appendingPathComponent("Converted.photonslibrary"), photo)
    }

    func testReferenceMigrationKeepsVersionsAndOrganizationWithoutPreviews() throws {
        let (source, output, photo) = try fixture()
        let original = try Data(contentsOf: source)
        var last = (0, 0)
        let result = try LightroomMigration.convert(source, to: output) { done, total in
            XCTAssertGreaterThanOrEqual(done, last.0)
            last = (done, total)
        }
        XCTAssertGreaterThan(last.1, 0)
        XCTAssertEqual(last.0, last.1)
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual([result.imported, result.unavailable, result.skipped, result.stacks], [3, 1, 2, 1])
        let catalog = try Catalog.open(at: output)
        let rows = try catalog.dbQueue.read { try Asset.fetchAll($0) }
        XCTAssertEqual(rows.map(\.filename).sorted(), ["missing.DNG", "original.png", "original.png"])
        let master = try XCTUnwrap(rows.first { $0.rating == 5 })
        let copy = try XCTUnwrap(rows.first { $0.rating == 3 })
        let missing = try XCTUnwrap(rows.first { $0.filename == "missing.DNG" })
        XCTAssertEqual(try catalog.fileURL(for: master).resolvingSymlinksInPath(), photo.resolvingSymlinksInPath())
        XCTAssertEqual(try catalog.fileURL(for: copy), try catalog.fileURL(for: master))
        XCTAssertEqual(master.contentHash, try FileHasher.sha256(of: photo))
        XCTAssertNotEqual(copy.id, master.id)
        XCTAssertEqual(master.flag, "pick")
        XCTAssertEqual(copy.flag, "reject")
        XCTAssertEqual(master.colorLabel?.lowercased(), "blue")
        XCTAssertNotNil(master.stackId)
        XCTAssertEqual(master.stackId, missing.stackId)
        XCTAssertEqual(master.stackRank, 0)
        XCTAssertTrue(missing.missing)
        XCTAssertEqual(try catalog.keywords(assetId: master.id), ["Night"])
        let album = try XCTUnwrap(catalog.album(named: "Trip"))
        let group = try XCTUnwrap(catalog.album(named: "Travel"))
        XCTAssertEqual(album.parentId, group.id)
        XCTAssertNil(try catalog.album(named: "Smart"))
        XCTAssertEqual(try catalog.albumAssetIDs(album.id), [copy.id])
        let settings = try catalog.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT settings FROM lightroom_edits WHERE asset_id = ? AND copy_name = 'Dark'", arguments: [copy.id])
        }
        XCTAssertEqual(settings, "s = { Exposure2012 = -1 }")
        XCTAssertEqual(try catalog.integrityCheck(), "ok")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: catalog.layout.previewsURL.path).isEmpty)
    }

    func testAdjustmentToggleAndDistinctEdits() throws {
        let (source, output, _) = try fixture()
        for enabled in [false, true] {
            let target = output.appendingPathExtension(enabled ? "with" : "without")
            let result = try LightroomMigration.convert(source, to: target, includeAdjustments: enabled)
            XCTAssertEqual(result.adjusted, enabled ? 2 : 0)
            let catalog = try Catalog.open(at: target)
            let master = try XCTUnwrap(catalog.assets().first { $0.rating == 5 })
            let copy = try XCTUnwrap(catalog.assets().first { $0.rating == 3 })
            XCTAssertEqual(try catalog.develop(forAsset: master.id).light.exposure, enabled ? 1 : 0)
            XCTAssertEqual(try catalog.develop(forAsset: copy.id).light.exposure, enabled ? -1 : 0)
            XCTAssertEqual(master.historyEnd, enabled ? 2 : 0)
            XCTAssertEqual(try catalog.dbQueue.read { try Int.fetchOne($0, sql: "SELECT count(settings) FROM lightroom_edits") }, enabled ? 2 : 0)
        }
    }

    func testOnlyGlobalScalarsAndExplicitWhiteBalance() {
        let edit = LightroomAdjustments.convert(#"s = { Exposure2012 = 0.6, Mask = { Exposure2012 = -3 }, Comment = "}, Temperature=4000", Temperature = 5000, WhiteBalance = "As Shot", CropAngle = -0.3, Highlights2012 = -44, Vibrance = 25 }"#)
        XCTAssertEqual(edit.light.exposure, 0.6)
        XCTAssertEqual(edit.light.highlights, -44)
        XCTAssertNil(edit.light.temperature)
        XCTAssertEqual(edit.color.vibrance, 25)
        XCTAssertEqual(edit.geometry.rotationDegrees, 0.3)
        let manual = LightroomAdjustments.convert(#"s = { WhiteBalance = "Custom", Temperature = 4300, Tint = -15, CropLeft = 0.1, CropRight = 1, CropTop = 0, CropBottom = 1 }"#)
        XCTAssertEqual(manual.light.temperature, 4300)
        XCTAssertEqual(manual.light.tint, -15)
        XCTAssertEqual(manual.geometry.cropRect.left, 0.1, accuracy: 1e-10)
    }

    func testRestoringOriginalReplacesPendingIdentity() throws {
        let (source, output, photo) = try fixture()
        _ = try LightroomMigration.convert(source, to: output)
        let catalog = try Catalog.open(at: output)
        let missing = try XCTUnwrap(catalog.dbQueue.read { try Asset.fetchAll($0) }.first(where: { $0.missing }))
        let file = try catalog.fileURL(for: missing)
        try FileManager.default.copyItem(at: photo, to: file)
        XCTAssertEqual(try catalog.refreshAvailability(resolvePending: false).pendingOriginals, 1)
        XCTAssertTrue(try XCTUnwrap(catalog.asset(id: missing.id)).missing)
        XCTAssertEqual(try catalog.refreshAvailability().relinked, 1)
        XCTAssertEqual(try catalog.dbQueue.read { try Asset.fetchOne($0, key: missing.id) }?.contentHash, try FileHasher.sha256(of: file))
    }

    func testLocalCatalogWhenProvided() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["PHOTONS_LR_FIXTURE"] else { throw XCTSkip("Optional Lightroom catalog") }
        let file = URL(fileURLWithPath: path)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".photonslibrary")
        defer { if FileManager.default.fileExists(atPath: out.path) { try? FileManager.default.removeItem(at: out) } }
        let before = try FileHasher.sha256(of: file)
        let result = try LightroomMigration.convert(file, to: out, includeAdjustments: env["PHOTONS_LR_SKIP_EDITS"] == nil) { done, _ in
            if done % 25 == 0 { print("LIBTEST processed=\(done)") }
        }
        XCTAssertEqual(try FileHasher.sha256(of: file), before)
        let catalog = try Catalog.open(at: out)
        XCTAssertEqual(try catalog.integrityCheck(), "ok")
        let photos = try catalog.dbQueue.read { try Asset.fetchAll($0) }
        XCTAssertEqual(photos.count, result.imported)
        let edits = try catalog.dbQueue.read { try Int.fetchOne($0, sql: "SELECT count(settings) FROM lightroom_edits") }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: catalog.layout.previewsURL.path).isEmpty)
        let offline = try photos.filter { !FileManager.default.isReadableFile(atPath: try catalog.fileURL(for: $0).path) }.count
        XCTAssertEqual(offline, result.unavailable)
        if env["PHOTONS_LR_SKIP_EDITS"] != nil {
            XCTAssertEqual(edits, 0)
            XCTAssertTrue(photos.allSatisfy { $0.developJson == "{}" && $0.editTime == nil })
        }
        print("LIBTEST adjusted=\(result.adjusted) imported=\(photos.count) unavailable=\(offline) skipped=\(result.skipped) stacks=\(result.stacks) members=\(photos.filter { $0.stackId != nil }.count) rated=\(photos.filter { $0.rating > 0 }.count) settings=\(edits ?? 0)")
        guard let destination = env["PHOTONS_LR_KEEP_NEW"] else { return }
        // This opt-in acceptance path never accepts an existing library as a
        // destination or as merge input. Only the fresh conversion is retained.
        let sample = URL(fileURLWithPath: destination, isDirectory: true)
        let fm = FileManager.default
        guard sample.pathExtension == LibraryLayout.packageExtension,
              !fm.fileExists(atPath: sample.path) else { throw CatalogError.packageExists(sample) }
        let changed = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".photonslibrary")
        let merged = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".photonslibrary")
        let row = try XCTUnwrap(photos.first { !$0.missing && $0.stackRank != 0 } ?? photos.first)
        let originalEdit = try catalog.develop(forAsset: row.id)
        try catalog.dbQueue.close()
        try fm.copyItem(at: out, to: changed)
        defer { try? fm.removeItem(at: changed) }
        let alternate = try Catalog.open(at: changed)
        var edit = originalEdit
        edit.light.exposure = edit.light.exposure == 1.25 ? -1.25 : 1.25
        try alternate.appendDevelop(edit, label: "Exposure", forAsset: row.id)
        try alternate.dbQueue.close()
        let plan = try LibraryMerge.prepare(sources: [out, changed])
        XCTAssertEqual(plan.conflictCount, 1)
        XCTAssertEqual(plan.duplicateCount, photos.count - 1)
        try plan.commit(to: merged)
        defer { try? fm.removeItem(at: merged) }
        let target = try Catalog.open(at: merged)
        let versions = try XCTUnwrap(target.album(named: XCTUnwrap(plan.conflictAlbumName)))
        let members = try target.assets(AssetFilter(albumIds: [versions.id]))
        let exposures = try members.map { try target.develop(forAsset: $0.id).light.exposure }.sorted()
        XCTAssertEqual(exposures, [edit.light.exposure, originalEdit.light.exposure].sorted())
        XCTAssertEqual(try target.stats().total, photos.count + 1)
        XCTAssertEqual(try target.integrityCheck(), "ok")
        print("LIBTEST duplicates=\(plan.duplicateCount) conflicts=\(plan.conflictCount) versions=\(members.count) total=\(try target.stats().total)")
        try target.dbQueue.close()
        XCTAssertEqual(try FileHasher.sha256(of: file), before)
        try LibraryMerge.publish(at: sample) { try fm.copyItem(at: out, to: $0) }
    }

    func testCatalogOnlyMatchesNativeUneditedImport() throws {
        let (source, output, photo) = try fixture()
        let native = try Catalog.create(at: output.appendingPathExtension("native"))
        _ = try ImportService(catalog: native).run(sources: [photo], options: ImportOptions())
        let queue = try DatabaseQueue(path: source.path)
        try queue.write { db in
            try db.execute(sql: "DELETE FROM Adobe_images WHERE id_local != 10")
            try db.execute(sql: "UPDATE Adobe_images SET rating=0,pick=0,colorLabels=''")
        }
        try queue.close()
        _ = try LightroomMigration.convert(source, to: output, includeAdjustments: false)
        let plan = try LibraryMerge.prepare(sources: [native.layout.packageURL, output])
        XCTAssertEqual(plan.duplicateCount, 1)
        XCTAssertEqual(plan.conflictCount, 0)
    }

    func testMalformedStackAbortsWithoutPartialLibrary() throws {
        let (source, output, _) = try fixture()
        let queue = try DatabaseQueue(path: source.path)
        try queue.write { try $0.execute(sql: "UPDATE AgLibraryFolderStackImage SET stack=NULL") }
        try queue.close()
        XCTAssertThrowsError(try LightroomMigration.convert(source, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testCancellationCleansPartialOutputAndRejectsPreviewPackage() throws {
        let (source, output, _) = try fixture()
        XCTAssertThrowsError(try LightroomMigration.convert(source, to: output) { done, _ in
            if done > 0 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        let preview = source.deletingLastPathComponent().appendingPathComponent("Travel Smart Previews.lrdata")
        XCTAssertThrowsError(try LightroomMigration.convert(preview, to: output))
        let nested = preview.appendingPathComponent("decoy.lrcat")
        try FileManager.default.copyItem(at: source, to: nested)
        XCTAssertThrowsError(try LightroomMigration.convert(nested, to: output))
        try Data().write(to: source.appendingPathExtension("lock"))
        XCTAssertThrowsError(try LightroomMigration.convert(source, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testExistingDestinationIsNeverReplacedOrRemoved() throws {
        let (source, output, _) = try fixture()
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let sentinel = output.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: sentinel)
        XCTAssertThrowsError(try LightroomMigration.convert(source, to: output))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), ["keep.txt"])
    }
}
