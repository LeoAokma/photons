import XCTest
import GRDB
import GRDBSQLite
@testable import PhotonsCatalog

/// §623 — batch SQL over selections larger than SQLite's `SQLITE_MAX_VARIABLE_NUMBER` (32766).
/// Each test builds a real 33,000-asset library and drives the public catalog verbs end to end.
final class InChunking623Tests: XCTestCase {

    private static let assetCount = 33_000
    private var workDir: URL!
    private var library: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-inchunk623-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        library = workDir.appendingPathComponent("Large.photonslibrary", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func makeLargeLibrary() throws -> (Catalog, [String]) {
        let catalog = try Catalog.create(at: library)
        let ids = (0 ..< Self.assetCount).map { String(format: "asset-%05d", $0) }
        try catalog.dbQueue.write { db in
            // macOS's system SQLite is compiled with MAX_VARIABLE_NUMBER=500000, so an unchunked
            // 33k-statement would silently pass here. Pin this connection to SQLite's documented
            // default (32766) so the regression gate really tests the chunking.
            sqlite3_limit(db.sqliteConnection, SQLITE_LIMIT_VARIABLE_NUMBER, 32_766)
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES ('r1', 'Root', '/tmp/inchunk623-root', 'reference', 'online', '2026-01-01T00:00:00Z')
                """)
            let stmt = try db.makeStatement(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, imported_at, deleted)
                VALUES (?, 'r1', ?, ?, 'jpg', 'jpeg', 8, 0, ?, '2026-01-01T00:00:00Z', 0)
                """)
            for (i, id) in ids.enumerated() {
                let rel = String(format: "IMG_%05d.jpg", i)
                let hash = String(format: "%064d", i)
                try stmt.execute(arguments: [id, rel, rel, hash])
            }
        }
        return (catalog, ids)
    }

    private func scalar(_ catalog: Catalog, _ sql: String) throws -> Int {
        try catalog.dbQueue.read { db in try Int.fetchOne(db, sql: sql) ?? 0 }
    }

    func testUpdateMetadataAndMarkCheckedOverLimit() throws {
        let (catalog, ids) = try makeLargeLibrary()
        XCTAssertGreaterThan(ids.count, 32_766)

        // Boundary check across the 400/401 chunk seam: a 401-id selection must apply to all 401.
        let boundary = Array(ids.prefix(401))
        XCTAssertEqual(try catalog.setRating(2, forAssets: boundary), 401)
        XCTAssertEqual(try scalar(catalog, "SELECT COUNT(*) FROM assets WHERE rating = 2"), 401)

        XCTAssertEqual(try catalog.setRating(3, forAssets: ids), 33_000)
        XCTAssertEqual(try scalar(catalog, "SELECT COUNT(*) FROM assets WHERE rating = 3"), 33_000)

        XCTAssertEqual(try catalog.setFlag("pick", forAssets: ids), 33_000)
        XCTAssertEqual(try scalar(catalog, "SELECT COUNT(*) FROM assets WHERE flag = 'pick'"), 33_000)

        try catalog.markChecked(ids)
        XCTAssertEqual(try scalar(catalog, "SELECT COUNT(*) FROM assets WHERE checked_at IS NOT NULL"), 33_000)
    }

    func testDeleteAssetsOverLimit() throws {
        let (catalog, ids) = try makeLargeLibrary()
        XCTAssertGreaterThan(ids.count, 32_766)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO asset_history(asset_id, seq, develop_json, created_at)
                VALUES (?, 0, '{}', '2026-01-01T00:00:00Z')
                """, arguments: [ids[0]])
            try db.execute(sql: "INSERT INTO asset_metadata(asset_id) VALUES (?)", arguments: [ids[0]])
            try db.execute(sql: """
                INSERT INTO develop_quarantine(asset_id, develop_json, develop_version, reason, quarantined_at)
                VALUES (?, '{}', 1, 'test', '2026-01-01T00:00:00Z')
                """, arguments: [ids[0]])
        }

        let report = try catalog.deleteAssets(ids: ids)
        XCTAssertEqual(report.assets, 33_000)
        XCTAssertEqual(report.history, 1)
        XCTAssertEqual(report.metadata, 1)
        XCTAssertEqual(report.quarantine, 1)
        XCTAssertEqual(try scalar(catalog, "SELECT COUNT(*) FROM assets"), 0)
        XCTAssertEqual(try scalar(catalog, "SELECT COUNT(*) FROM develop_quarantine"), 0)
    }

    func testAlbumMembershipAddMembershipRemoveOverLimit() throws {
        let (catalog, ids) = try makeLargeLibrary()
        XCTAssertGreaterThan(ids.count, 32_766)

        let album = try catalog.createAlbum(named: "Large")
        XCTAssertEqual(try catalog.addAssets(ids, toAlbum: album.id), 33_000)

        let sample = Array(ids.prefix(500))
        let memberships = try catalog.albumMemberships(assetIDs: sample)
        XCTAssertEqual(memberships.count, 500)
        XCTAssertTrue(memberships.values.allSatisfy { $0 == [album.id] })

        XCTAssertEqual(try catalog.removeAssets(ids, fromAlbum: album.id), 33_000)
        XCTAssertEqual(try scalar(catalog, "SELECT COUNT(*) FROM album_assets"), 0)
    }
}
