import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 663 — a migration failure after an earlier step committed must restore the pre-migration snapshot.
final class MigrationRollback663Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-rollback-663-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func makeV10Library(at pkg: URL, sabotageV12: Bool) throws -> LibraryLayout {
        let layout = LibraryLayout(packageURL: pkg)
        try layout.ensureDirectories()
        let queue = try DatabasePool(path: layout.databaseURL.path, configuration: Catalog.configuration())
        try Schema.migrate(queue, upTo: 10)
        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA user_version = 10")
        }
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, develop_json, develop_version,
                                   render_version, imported_at, deleted)
                VALUES('a1', 'r1', 'a1.jpg', 'a1.jpg', 'jpg', 'jpeg', 10, 0, 'hash-a1', '{}', 1, 1,
                       '2026-01-01T00:00:00Z', 0)
                """)
            for assetID in ["a1", "ghost"] {
                try db.execute(sql: """
                    INSERT INTO asset_histograms(asset_id, pixel_digest, scale, ceiling,
                                                 storage_version, bins, updated_at)
                    VALUES(?, 'digest', 1.0, 320.0, 1, ?, '2026-01-01T00:00:00Z')
                    """, arguments: [assetID, Data([1, 2, 3])])
            }
            if sabotageV12 {
                try db.execute(sql: "CREATE VIEW saved_filters AS SELECT 1 AS id")
            }
        }
        try queue.close()
        return layout
    }

    func testFailedMigrationRestoresPreMigrationSnapshot() throws {
        let pkg = workDir.appendingPathComponent("Failing.\(LibraryLayout.packageExtension)")
        let layout = try makeV10Library(at: pkg, sabotageV12: true)

        XCTAssertThrowsError(try Catalog.open(at: pkg))

        let queue = try DatabaseQueue(path: layout.databaseURL.path)
        defer { try? queue.close() }

        let userVersion = try queue.read { db in
            try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        }
        XCTAssertEqual(userVersion, 10)
        let v11Applied = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM grdb_migrations WHERE identifier = 'v11'") ?? 0
        }
        XCTAssertEqual(v11Applied, 0, "v11 must not leave a trace after rollback")
        let ghostCount = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset_histograms WHERE asset_id = 'ghost'") ?? 0
        }
        XCTAssertEqual(ghostCount, 1, "the orphan histogram must come back with the snapshot")
        let savedFiltersType = try queue.read { db in
            try String.fetchOne(db, sql: "SELECT type FROM sqlite_master WHERE name = 'saved_filters'")
        }
        XCTAssertEqual(savedFiltersType, "view", "saved_filters must be the pre-migration view again")

        let backup = layout.backupsURL.appendingPathComponent("library.bak-v10.db")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path), "snapshot must be kept")
    }

    func testSuccessStillMigratesAndSnapshots() throws {
        let pkg = workDir.appendingPathComponent("Healthy.\(LibraryLayout.packageExtension)")
        let layout = try makeV10Library(at: pkg, sabotageV12: false)

        let catalog = try Catalog.open(at: pkg)
        let userVersion = try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        }
        XCTAssertEqual(userVersion, Schema.version)
        XCTAssertEqual(catalog.schemaVersionApplied, Schema.version)

        let savedFiltersType = try catalog.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT type FROM sqlite_master WHERE name = 'saved_filters'")
        }
        XCTAssertEqual(savedFiltersType, "table")
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO saved_filters(id, name, filter_json, created_at)
                VALUES('f1', 'mine', '{}', '2026-01-01T00:00:00Z')
                """)
        }

        let assetCount = try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assets") ?? 0
        }
        XCTAssertEqual(assetCount, 1)
        let ghostCount = try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset_histograms WHERE asset_id = 'ghost'") ?? 0
        }
        XCTAssertEqual(ghostCount, 0, "v11 must sweep the orphan histogram")
        let liveCount = try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset_histograms WHERE asset_id = 'a1'") ?? 0
        }
        XCTAssertEqual(liveCount, 1)

        let backup = layout.backupsURL.appendingPathComponent("library.bak-v10.db")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path), "snapshot must be taken")
    }
}
