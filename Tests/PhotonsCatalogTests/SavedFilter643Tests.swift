import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 643 — 命名保存的筛选：schema v12 + `Catalog` CRUD。
final class SavedFilter643Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-saved-filter-643-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func newLibrary(_ name: String = "Saved") throws -> (URL, Catalog) {
        let pkg = workDir.appendingPathComponent("\(name).\(LibraryLayout.packageExtension)")
        return (pkg, try Catalog.create(at: pkg))
    }

    private func userVersion(_ catalog: Catalog) throws -> Int {
        try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        }
    }

    // MARK: - 1. CRUD

    func testSaveListCaseInsensitiveUpsertAndDelete() throws {
        let (_, catalog) = try newLibrary()
        XCTAssertEqual(try catalog.savedFilters(), [])

        let alpha = try catalog.saveNamedFilter(name: "alpha", filterJSON: "{\"a\":1}", sort: "newest")
        XCTAssertFalse(alpha.id.isEmpty)
        XCTAssertFalse(alpha.createdAt.isEmpty)
        XCTAssertEqual(alpha.name, "alpha")
        XCTAssertEqual(alpha.filterJSON, "{\"a\":1}")
        XCTAssertEqual(alpha.sort, "newest")

        let beta = try catalog.saveNamedFilter(name: "Beta", filterJSON: "{\"b\":2}")
        XCTAssertFalse(beta.id.isEmpty)
        XCTAssertFalse(beta.createdAt.isEmpty)
        XCTAssertNil(beta.sort)

        let initial = try catalog.savedFilters()
        XCTAssertEqual(initial.map(\.name), ["alpha", "Beta"])
        XCTAssertEqual(initial.map(\.id), [alpha.id, beta.id])

        // NOCASE upsert: same row (id and created_at kept), name updated to trimmed spelling.
        let alphaAgain = try catalog.saveNamedFilter(name: "ALPHA", filterJSON: "{\"a\":2}")
        XCTAssertEqual(alphaAgain.id, alpha.id)
        XCTAssertEqual(alphaAgain.createdAt, alpha.createdAt)
        XCTAssertEqual(alphaAgain.name, "ALPHA")
        XCTAssertEqual(alphaAgain.filterJSON, "{\"a\":2}")
        let afterUpsert = try catalog.savedFilters()
        XCTAssertEqual(afterUpsert.count, 2)
        XCTAssertEqual(afterUpsert.first(where: { $0.id == alpha.id })?.filterJSON, "{\"a\":2}")
        XCTAssertEqual(afterUpsert.first(where: { $0.id == beta.id })?.filterJSON, "{\"b\":2}")

        let gamma = try catalog.saveNamedFilter(name: "  gamma  ", filterJSON: "{}")
        XCTAssertEqual(gamma.name, "gamma")

        XCTAssertThrowsError(try catalog.saveNamedFilter(name: "   ", filterJSON: "{}")) { error in
            XCTAssertEqual(error as? SavedFilterError, .emptyName)
        }

        XCTAssertTrue(try catalog.deleteNamedFilter(name: "beta"))
        XCTAssertEqual(try catalog.savedFilters().count, 2)
        XCTAssertFalse(try catalog.deleteNamedFilter(name: "beta"))

        XCTAssertTrue(try catalog.deleteNamedFilter(id: alpha.id))
        XCTAssertEqual(try catalog.savedFilters().map(\.id), [gamma.id])
        XCTAssertFalse(try catalog.deleteNamedFilter(id: "nope"))
    }

    // MARK: - 2. v11 → v12 migration & replay

    func testV11LibraryMigratesToV12AndReplays() throws {
        let pkg = workDir.appendingPathComponent("Old.\(LibraryLayout.packageExtension)")
        let layout = LibraryLayout(packageURL: pkg)
        try layout.ensureDirectories()
        let queue = try DatabaseQueue(path: layout.databaseURL.path,
                                      configuration: Catalog.configuration())
        try Schema.migrate(queue, upTo: 11)
        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA user_version = 11")
        }
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, imported_at, deleted)
                VALUES('a1', 'r1', 'a1.jpg', 'a1.jpg', 'jpg', 'jpeg', 10, 0,
                       'hash-a1', '2026-01-01T00:00:00Z', 0)
                """)
        }
        try queue.close()

        let migrated = try Catalog.open(at: pkg)
        XCTAssertEqual(try userVersion(migrated), 12)
        XCTAssertEqual(migrated.schemaVersionApplied, Schema.version)
        XCTAssertEqual(try migrated.savedFilters(), [])
        XCTAssertEqual(try assetCount(migrated), 1)

        // Replay: lose both the GRDB record and the user_version stamp; reopening must not throw.
        try migrated.dbQueue.write { db in
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v12'")
            try db.execute(sql: "PRAGMA user_version = 11")
        }
        let replayed = try Catalog.open(at: pkg)
        XCTAssertEqual(try userVersion(replayed), 12)
        XCTAssertEqual(replayed.schemaVersionApplied, Schema.version)
        XCTAssertEqual(try replayed.savedFilters(), [])
        XCTAssertEqual(try assetCount(replayed), 1)
    }

    private func assetCount(_ catalog: Catalog) throws -> Int {
        try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assets") ?? 0
        }
    }
}
