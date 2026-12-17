import XCTest
import Foundation
import CryptoKit
import GRDB
import PhotonsCore
@testable import PhotonsCatalog

/// 636 — migration snapshots must never overwrite an existing backup, and retention must cover
/// every `library.bak-*` file (including historical `library.bak-pre-…` names) while leaving
/// unrelated files in `backups/` alone.
final class BackupSnapshot636Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-backup636-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func packageURL(_ name: String = "L") -> URL {
        workDir.appendingPathComponent("\(name).\(LibraryLayout.packageExtension)")
    }

    /// Fabricate a v2 library the way DevelopTests does: v1+v2 DDL, `user_version = 2`, one row.
    private func makeV2Library(at pkg: URL) throws {
        let layout = LibraryLayout(packageURL: pkg)
        try layout.ensureDirectories()
        let rootID = UUID().uuidString
        let queue = try DatabaseQueue(path: layout.databaseURL.path, configuration: Catalog.configuration())
        try Schema.migrate(queue, upTo: 2)
        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA user_version = 2")
        }
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES(?, 'src', ?, 'reference', 'online', ?)
                """, arguments: [rootID, workDir.appendingPathComponent("src").path, ISO8601.now()])
        }
        try queue.close()
    }

    private func backupNames(_ layout: LibraryLayout) throws -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: layout.backupsURL.path)) ?? []
    }

    func testExistingSnapshotIsPreservedAndASecondCopyIsWritten() throws {
        let pkg = packageURL()
        let layout = LibraryLayout(packageURL: pkg)
        try makeV2Library(at: pkg)

        var first: Catalog? = try Catalog.open(at: pkg)
        XCTAssertEqual(first?.schemaVersionApplied, Schema.version)
        let plainURL = layout.backupsURL.appendingPathComponent("library.bak-v2.db")
        let firstData = try Data(contentsOf: plainURL)
        let firstDigest = Self.sha256(firstData)
        XCTAssertFalse(firstData.isEmpty)

        // Push the main library back to v2 so reopening triggers another pre-migration snapshot.
        try first?.dbQueue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA user_version = 2")
        }
        first = nil

        let reopened = try Catalog.open(at: pkg)
        XCTAssertEqual(reopened.schemaVersionApplied, Schema.version)
        XCTAssertEqual(try reopened.dbQueue.read { db in
            try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        }, Schema.version)

        let preservedData = try Data(contentsOf: plainURL)
        XCTAssertEqual(Self.sha256(preservedData), firstDigest,
                       "library.bak-v2.db must not be overwritten by a second snapshot")
        XCTAssertEqual(preservedData, firstData)

        let names = try backupNames(layout)
        let timestamped = names.filter {
            $0.hasPrefix("library.bak-v2-") && $0.hasSuffix(".db") && $0 != "library.bak-v2.db"
        }
        XCTAssertFalse(timestamped.isEmpty, "expected a second timestamped copy, got \(names)")
    }

    func testRetentionKeepsOnlyTwoNewestBackupFiles() throws {
        let pkg = packageURL()
        let layout = LibraryLayout(packageURL: pkg)
        try makeV2Library(at: pkg)
        try FileManager.default.createDirectory(at: layout.backupsURL, withIntermediateDirectories: true)

        let fm = FileManager.default
        let now = Date()
        let v1 = layout.backupsURL.appendingPathComponent("library.bak-v1.db")
        let pre = layout.backupsURL.appendingPathComponent("library.bak-pre-autocolor-20260101-000000.db")
        let v2 = layout.backupsURL.appendingPathComponent("library.bak-v2.db")
        let other = layout.backupsURL.appendingPathComponent("other.txt")
        try Data("v1".utf8).write(to: v1)
        try Data("pre".utf8).write(to: pre)
        try Data("v2".utf8).write(to: v2)
        try Data("other".utf8).write(to: other)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-4000)], ofItemAtPath: other.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-3000)], ofItemAtPath: v1.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-2000)], ofItemAtPath: pre.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-1000)], ofItemAtPath: v2.path)

        _ = try Catalog.open(at: pkg)

        XCTAssertTrue(fm.fileExists(atPath: other.path), "files without library.bak- prefix must be untouched")
        let names = try backupNames(layout)
        let backups = names.filter { $0.hasPrefix("library.bak-") }
        XCTAssertEqual(backups.count, 2, "expected two newest backups, got \(names)")
        let timestamped = names.filter { $0.hasPrefix("library.bak-v2-") && $0.hasSuffix(".db") }
        XCTAssertEqual(timestamped.count, 1, "the fresh timestamped copy must survive, got \(names)")
        XCTAssertTrue(backups.contains(timestamped[0]))
        XCTAssertTrue(backups.contains("library.bak-v2.db"), "second-newest file kept, got \(names)")
    }
}

private extension BackupSnapshot636Tests {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
