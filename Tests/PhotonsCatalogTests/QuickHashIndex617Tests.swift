import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 617 — the duplicate-import prefilter (`assetUnchangedCandidate`) must hit
/// `idx_assets_quick` instead of scanning the whole `assets` table.
final class QuickHashIndex617Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-quickhash-617-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func newLibrary(_ name: String = "L") throws -> (URL, Catalog) {
        let pkg = workDir.appendingPathComponent("\(name).\(LibraryLayout.packageExtension)")
        return (pkg, try Catalog.create(at: pkg))
    }

    private func indexNames(_ catalog: Catalog) throws -> [String] {
        try catalog.dbQueue.read { db in
            try Row.fetchAll(db, sql: "PRAGMA index_list(assets)").map { $0["name"] as String }
        }
    }

    private func userVersion(_ catalog: Catalog) throws -> Int {
        try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        }
    }

    private func duplicateImportPlan(_ catalog: Catalog) throws -> String {
        try catalog.dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN
                SELECT * FROM assets WHERE quick_hash = ? AND size = ? AND mtime = ? LIMIT 1
                """, arguments: ["preview-quick-hash", 12_345, 1_700_000_000.5])
            return rows.map { $0["detail"] as String }.joined(separator: "\n")
        }
    }

    // MARK: - 1. fresh catalog

    func testFreshCatalogHasTheQuickHashIndex() throws {
        let (_, catalog) = try newLibrary("Fresh")

        XCTAssertEqual(try userVersion(catalog), Schema.version)
        XCTAssertEqual(try userVersion(catalog), 11)
        let names = try indexNames(catalog)
        XCTAssertTrue(names.contains("idx_assets_quick"),
                      "PRAGMA index_list(assets) = \(names)")

        let plan = try duplicateImportPlan(catalog)
        print("617 EXPLAIN QUERY PLAN:\n\(plan)")
        XCTAssertTrue(plan.contains("USING INDEX idx_assets_quick"), "plan: \(plan)")
        XCTAssertFalse(plan.contains("SCAN assets"), "plan: \(plan)")
    }

    // MARK: - 2. v9 → v10 migration keeps rows

    func testV9LibraryMigratesToV10AndKeepsRows() throws {
        let pkg = workDir.appendingPathComponent("Old.\(LibraryLayout.packageExtension)")
        let layout = LibraryLayout(packageURL: pkg)
        try layout.ensureDirectories()
        let queue = try DatabaseQueue(path: layout.databaseURL.path,
                                      configuration: Catalog.configuration())
        try Schema.migrate(queue, upTo: 9)
        try queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA user_version = 9") }

        let id = "asset-617"
        let quickHash = "quick-617"
        let size = 54_321
        let mtime = 1_700_000_123.25
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, quick_hash, develop_json, develop_version,
                                   render_version, imported_at, deleted)
                VALUES(?, 'r1', 'photo.jpg', 'photo.jpg', 'jpg', 'jpeg', ?, ?, 'content-617', ?,
                       '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                """, arguments: [id, size, mtime, quickHash])
        }
        try queue.close()

        let migrated = try Catalog.open(at: pkg)
        XCTAssertEqual(migrated.schemaVersionApplied, Schema.version)
        XCTAssertEqual(try userVersion(migrated), 11)
        XCTAssertTrue(try indexNames(migrated).contains("idx_assets_quick"))

        let kept = try XCTUnwrap(try migrated.asset(id: id))
        XCTAssertEqual(kept.quickHash, quickHash)
        XCTAssertEqual(kept.size, size)
        XCTAssertEqual(kept.mtime, mtime)

        let hit = try XCTUnwrap(try migrated.assetUnchangedCandidate(
            quickHash: quickHash, size: size, mtime: mtime))
        XCTAssertEqual(hit.id, id)
    }

    // MARK: - 3. replayable

    func testTheIndexIsReplayable() throws {
        let (pkg, catalog) = try newLibrary("Replay")
        try catalog.dbQueue.write { db in
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v10'")
            try db.execute(sql: "PRAGMA user_version = 9")
        }

        let reopened = try Catalog.open(at: pkg)
        XCTAssertEqual(reopened.schemaVersionApplied, Schema.version)
        XCTAssertEqual(try userVersion(reopened), 11)
        XCTAssertTrue(try indexNames(reopened).contains("idx_assets_quick"))
    }
}
