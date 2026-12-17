import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 628 — deleting assets/roots sweeps `asset_histograms` (no FK), and v11 removes the orphans left
/// behind by older builds.
final class HistogramOrphanSweep628Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-histogram-628-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    // MARK: - fixtures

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

    private func insertHistogram(_ db: Database, assetID: String, digest: String = "digest") throws {
        try db.execute(sql: """
            INSERT INTO asset_histograms(asset_id, pixel_digest, scale, ceiling,
                                         storage_version, bins, updated_at)
            VALUES(?, ?, 1.0, 320.0, 1, ?, '2026-01-01T00:00:00Z')
            """, arguments: [assetID, digest, Data([1, 2, 3])])
    }

    private func newLibrary(_ name: String = "L") throws -> (URL, Catalog) {
        let pkg = workDir.appendingPathComponent("\(name).\(LibraryLayout.packageExtension)")
        return (pkg, try Catalog.create(at: pkg))
    }

    private func userVersion(_ catalog: Catalog) throws -> Int {
        try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        }
    }

    private func histogramCount(_ catalog: Catalog) throws -> Int {
        try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset_histograms") ?? 0
        }
    }

    // MARK: - deleteAssets

    func testDeleteAssetsRemovesItsHistogramRows() throws {
        let (_, catalog) = try newLibrary("Delete")
        try catalog.dbQueue.write { db in
            try insertRoot(db)
            try insertAsset(db, id: "a")
            try insertAsset(db, id: "b")
            try insertHistogram(db, assetID: "a")
            try insertHistogram(db, assetID: "b")
        }

        let report = try catalog.deleteAssets(ids: ["a"])
        XCTAssertEqual(report.histograms, 1)
        XCTAssertEqual(try catalog.rowCount("asset_histograms", assetIDs: ["a"]), 0)
        XCTAssertEqual(try catalog.rowCount("asset_histograms", assetIDs: ["b"]), 1)
    }

    // MARK: - removeSourceRoot

    func testRemoveSourceRootRemovesHistogramRows() throws {
        let (_, catalog) = try newLibrary("Root")
        try catalog.dbQueue.write { db in
            try insertRoot(db)
            try insertAsset(db, id: "a")
            try insertAsset(db, id: "b")
            try insertHistogram(db, assetID: "a")
            try insertHistogram(db, assetID: "b")
        }

        let report = try catalog.removeSourceRoot(id: "r1")
        XCTAssertEqual(report.histograms, 2)
        XCTAssertEqual(try histogramCount(catalog), 0)
    }

    // MARK: - v11 migration

    func testV10LibraryMigrationSweepsOrphanHistogramsAndKeepsLive() throws {
        let pkg = workDir.appendingPathComponent("Old.\(LibraryLayout.packageExtension)")
        let layout = LibraryLayout(packageURL: pkg)
        try layout.ensureDirectories()
        let queue = try DatabaseQueue(path: layout.databaseURL.path,
                                      configuration: Catalog.configuration())
        try Schema.migrate(queue, upTo: 10)
        try queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA user_version = 10") }

        try queue.write { db in
            try insertRoot(db)
            try insertAsset(db, id: "keep")
            try insertHistogram(db, assetID: "keep")
            try insertHistogram(db, assetID: "ghost")
        }
        try queue.close()

        let migrated = try Catalog.open(at: pkg)
        XCTAssertEqual(try userVersion(migrated), 12)
        XCTAssertEqual(migrated.schemaVersionApplied, Schema.version)
        XCTAssertEqual(try catalogRowCount(migrated, assetID: "ghost"), 0)
        XCTAssertEqual(try catalogRowCount(migrated, assetID: "keep"), 1)

        // Replay: lose both the GRDB record and the user_version stamp; reopening must not throw.
        try migrated.dbQueue.write { db in
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v11'")
            try db.execute(sql: "PRAGMA user_version = 10")
        }
        let replayed = try Catalog.open(at: pkg)
        XCTAssertEqual(try userVersion(replayed), 12)
        XCTAssertEqual(try catalogRowCount(replayed, assetID: "keep"), 1)
        XCTAssertEqual(try catalogRowCount(replayed, assetID: "ghost"), 0)
    }

    private func catalogRowCount(_ catalog: Catalog, assetID: String) throws -> Int {
        try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset_histograms WHERE asset_id = ?",
                             arguments: [assetID]) ?? 0
        }
    }
}
