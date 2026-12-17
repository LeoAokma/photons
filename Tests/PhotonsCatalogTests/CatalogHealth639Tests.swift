import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 639 — `Catalog.health()` / `Catalog.vacuum()`: quick_check, foreign_key_check, page/freelist
/// numbers and table row counts.
final class CatalogHealth639Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-health639-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func insertRoot(_ db: Database, id: String = "r1") throws {
        try db.execute(sql: """
            INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
            VALUES(?, 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
            """, arguments: [id, workDir.appendingPathComponent("src").path])
    }

    private func insertAsset(_ db: Database, id: String, rootID: String = "r1") throws {
        try db.execute(sql: """
            INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                               content_hash, develop_json, develop_version,
                               render_version, imported_at, deleted)
            VALUES(?, ?, ?, ?, 'jpg', 'jpeg', 10, 0, ?, '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
            """, arguments: [id, rootID, "\(id).jpg", "\(id).jpg", "hash-\(id)"])
    }

    private func insertHistogram(_ db: Database, assetID: String, digest: String) throws {
        try db.execute(sql: """
            INSERT INTO asset_histograms(asset_id, pixel_digest, scale, ceiling,
                                         storage_version, bins, updated_at)
            VALUES(?, ?, 1.0, 320.0, 1, ?, '2026-01-01T00:00:00Z')
            """, arguments: [assetID, digest, Data([1, 2, 3])])
    }

    private func seedFixture(_ catalog: Catalog) throws {
        try catalog.dbQueue.write { db in
            try insertRoot(db)
            try insertAsset(db, id: "a1")
            try insertAsset(db, id: "a2")
            try insertAsset(db, id: "a3")
            try db.execute(sql: "UPDATE assets SET deleted = 1 WHERE id = 'a3'")

            try insertHistogram(db, assetID: "a1", digest: "d1")
            try insertHistogram(db, assetID: "a2", digest: "d2")

            try db.execute(sql: """
                INSERT INTO asset_history(asset_id, seq, develop_json, label, created_at)
                VALUES('a1', 1, '{}', 'snap', '2026-01-01T00:00:00Z')
                """)

            try db.execute(sql: "INSERT INTO keywords(id, name) VALUES('k1', 'one')")
            try db.execute(sql: "INSERT INTO keywords(id, name) VALUES('k2', 'two')")
            try db.execute(sql: "INSERT INTO photo_keywords(asset_id, keyword_id) VALUES('a1', 'k1')")
            try db.execute(sql: "INSERT INTO photo_keywords(asset_id, keyword_id) VALUES('a2', 'k2')")

            try db.execute(sql: """
                INSERT INTO albums(id, name, sort, created_at)
                VALUES('al1', 'Trip', 0, '2026-01-01T00:00:00Z')
                """)

            try db.execute(sql: """
                INSERT INTO saved_filters(id, name, filter_json, sort, created_at)
                VALUES('sf1', 'night', '{}', NULL, '2026-01-01T00:00:00Z')
                """)
        }
    }

    private func newLibrary(_ name: String = "L") throws -> Catalog {
        let pkg = workDir.appendingPathComponent("\(name).\(LibraryLayout.packageExtension)")
        return try Catalog.create(at: pkg)
    }

    // MARK: - health

    func testHealthReportsIntegrityCountsAndFreelist() throws {
        let catalog = try newLibrary("Health")
        try seedFixture(catalog)

        let h = try catalog.health()
        XCTAssertTrue(h.integrityOK)
        XCTAssertEqual(h.foreignKeyViolations, 0)
        XCTAssertGreaterThan(h.pageCount, 0)
        XCTAssertGreaterThan(h.pageSize, 0)
        XCTAssertEqual(h.liveAssets, 2)
        XCTAssertEqual(h.deletedAssets, 1)
        XCTAssertEqual(h.assetRows, 3)
        XCTAssertEqual(h.histogramRows, 2)
        XCTAssertEqual(h.historyRows, 1)
        XCTAssertEqual(h.keywordRows, 2)
        XCTAssertEqual(h.photoKeywordRows, 2)
        XCTAssertEqual(h.albumRows, 1)
        XCTAssertEqual(h.savedFilters, 1)
    }

    // MARK: - vacuum

    func testVacuumKeepsDataAndReducesOrKeepsFreelist() throws {
        let catalog = try newLibrary("Vacuum")
        try seedFixture(catalog)

        try catalog.dbQueue.write { db in
            for i in 0..<300 {
                try insertAsset(db, id: "bulk-\(i)")
            }
            try db.execute(sql: "DELETE FROM assets WHERE id LIKE 'bulk-%' AND CAST(substr(id, 6) AS INTEGER) < 250")
        }

        let before = try catalog.health()
        let after = try catalog.vacuum()
        print("health639 vacuum before/after: pages \(before.pageCount)→\(after.pageCount), "
              + "freelist \(before.freelistCount)→\(after.freelistCount), "
              + "live \(before.liveAssets)→\(after.liveAssets), rows \(before.assetRows)→\(after.assetRows)")

        XCTAssertTrue(after.integrityOK)
        XCTAssertEqual(after.foreignKeyViolations, 0)
        XCTAssertEqual(after.liveAssets, before.liveAssets)
        XCTAssertEqual(after.assetRows, before.assetRows)
        XCTAssertLessThanOrEqual(after.freelistCount, before.freelistCount)
        XCTAssertLessThanOrEqual(after.pageCount, before.pageCount)
    }

    // MARK: - foreign_key_check

    func testForeignKeyViolationsAreCounted() throws {
        let catalog = try newLibrary("FK")
        try seedFixture(catalog)

        // A raw connection with FK enforcement off can plant a dangling row.
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = OFF")
        }
        let raw = try DatabaseQueue(path: catalog.layout.databaseURL.path, configuration: config)
        try raw.write { db in
            try db.execute(sql: """
                INSERT INTO photo_keywords(asset_id, keyword_id) VALUES('a1', 'no-such-keyword')
                """)
        }
        try raw.close()

        let h = try catalog.health()
        XCTAssertGreaterThanOrEqual(h.foreignKeyViolations, 1)
        XCTAssertEqual(h.photoKeywordRows, 3)
    }
}
