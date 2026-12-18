import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 715 — `CatalogStats.missing`（活着的缺失文件数）+ `library stats` 输出。
final class StatsMissing715Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!
    private var catalog: Catalog!

    private var photonsctlURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()        // Tests/PhotonsCatalogTests
            .deletingLastPathComponent()        // Tests
            .deletingLastPathComponent()        // worktree
            .appendingPathComponent(".build/debug/photonsctl")
    }

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-stats-missing-715-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("stats.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private func insertAssets() throws {
        let rows: [(id: String, filename: String, ext: String, kind: String, deleted: Int, missing: Int)] = [
            ("asset-715-a", "a.dng", "dng", "raw", 0, 0),
            ("asset-715-b", "b.dng", "dng", "raw", 0, 1),
            ("asset-715-c", "c.dng", "dng", "raw", 1, 1),
            ("asset-715-d", "d.dng", "dng", "raw", 1, 0),
        ]
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for row in rows {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, rating, develop_json, develop_version,
                                       render_version, imported_at, deleted, missing)
                    VALUES(?, 'r1', ?, ?, ?, ?, 10, 0, ?, 0, '{}', 1, 1, '2026-01-01T00:00:00Z', ?, ?)
                    """, arguments: [row.id, row.filename, row.filename, row.ext, row.kind,
                                     "hash-\(row.id)", row.deleted, row.missing])
            }
        }
    }

    func testStatsMissingCountsOnlyLiveMissing() throws {
        try insertAssets()

        let s = try catalog.stats()
        XCTAssertEqual(s.missing, 1)
        XCTAssertEqual(s.total, 2)
        XCTAssertEqual(s.deleted, try catalog.stats().deleted)
    }

    func testCliStatsCarriesMissing() throws {
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")

        try insertAssets()

        let result = try run(["library", "stats", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let data = Data(result.stdout.utf8)
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "stdout: \(result.stdout)")

        XCTAssertEqual(obj["missing"] as? Int, 1)
        for key in ["assets", "deleted", "rated", "bytes", "sessions", "keywords",
                    "albums", "savedFilters", "schemaVersion"] {
            XCTAssertNotNil(obj[key], "missing key \(key) in \(result.stdout)")
        }

        let text = try run(["library", "stats", pkgURL.path])
        XCTAssertEqual(text.status, 0, "stderr: \(text.stderr)")
        XCTAssertTrue(text.stdout.contains("missing"), "stdout: \(text.stdout)")
        XCTAssertTrue(text.stdout.contains("missing    1"), "stdout: \(text.stdout)")
    }

    private func run(_ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = photonsctlURL
        process.arguments = args
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus,
                String(decoding: outData, as: UTF8.self),
                String(decoding: errData, as: UTF8.self))
    }
}
