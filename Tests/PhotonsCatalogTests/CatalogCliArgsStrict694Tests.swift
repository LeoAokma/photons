import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 694 — `photonsctl library assets` 的 `--rating` / `--limit` 解析失败不再静默忽略，
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class CatalogCliArgsStrict694Tests: XCTestCase {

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
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")

        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-args-694-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("args.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, width, height, capture_time, capture_local_date,
                                   rating, flag, color_label, develop_json, develop_version,
                                   render_version, imported_at, deleted)
                VALUES
                ('asset-694-high', 'r1', 'high.jpg', 'high.jpg', 'jpg', 'jpeg', 1000, 1700000000,
                 'hash-cli-694-high', 4000, 3000, '2026-01-03T03:04:05Z', '2026-01-03',
                 5, 'pick', 'red', '{}', 1, 1, '2026-01-01T00:00:00Z', 0),
                ('asset-694-mid', 'r1', 'mid.jpg', 'mid.jpg', 'jpg', 'jpeg', 1000, 1700000000,
                 'hash-cli-694-mid', 4000, 3000, '2026-01-02T03:04:05Z', '2026-01-02',
                 3, NULL, NULL, '{}', 1, 1, '2026-01-01T00:00:00Z', 0),
                ('asset-694-low', 'r1', 'low.jpg', 'low.jpg', 'jpg', 'jpeg', 1000, 1700000000,
                 'hash-cli-694-low', 4000, 3000, '2026-01-01T03:04:05Z', '2026-01-01',
                 1, NULL, NULL, '{}', 1, 1, '2026-01-01T00:00:00Z', 0),
                ('asset-694-deleted', 'r1', 'deleted.jpg', 'deleted.jpg', 'jpg', 'jpeg', 1000, 1700000000,
                 'hash-cli-694-deleted', 4000, 3000, '2026-01-04T03:04:05Z', '2026-01-04',
                 5, NULL, NULL, '{}', 1, 1, '2026-01-01T00:00:00Z', 1)
                """)
        }
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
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

    private func rows(_ stdout: String) throws -> [[String: Any]] {
        let obj = try JSONSerialization.jsonObject(with: Data(stdout.utf8))
        return try XCTUnwrap(obj as? [[String: Any]], "stdout: \(stdout)")
    }

    func testBadRatingDies() throws {
        for bad in ["x", "6", "-1"] {
            let result = try run(["library", "assets", pkgURL.path, "--rating", bad, "--json"])
            XCTAssertNotEqual(result.status, 0, "--rating \(bad) should fail")
            XCTAssertTrue((result.stderr + result.stdout).contains("--rating expects an integer 0...5"),
                          "--rating \(bad) stderr: \(result.stderr) stdout: \(result.stdout)")
        }

        let rated = try run(["library", "assets", pkgURL.path, "--rating", "3", "--json"])
        XCTAssertEqual(rated.status, 0, "stderr: \(rated.stderr)")
        let ratedRows = try rows(rated.stdout)
        XCTAssertEqual(Set(ratedRows.compactMap { $0["id"] as? String }),
                       ["asset-694-high", "asset-694-mid"])
        XCTAssertTrue(ratedRows.allSatisfy { ($0["rating"] as? Int ?? -1) >= 3 })

        let all = try run(["library", "assets", pkgURL.path, "--rating", "0", "--json"])
        XCTAssertEqual(all.status, 0, "stderr: \(all.stderr)")
        let allRows = try rows(all.stdout)
        XCTAssertEqual(Set(allRows.compactMap { $0["id"] as? String }),
                       ["asset-694-high", "asset-694-mid", "asset-694-low"])
    }

    func testBadLimitDies() throws {
        for bad in ["x", "0", "-5"] {
            let result = try run(["library", "assets", pkgURL.path, "--limit", bad, "--json"])
            XCTAssertNotEqual(result.status, 0, "--limit \(bad) should fail")
            XCTAssertTrue((result.stderr + result.stdout).contains("--limit expects a positive integer"),
                          "--limit \(bad) stderr: \(result.stderr) stdout: \(result.stdout)")
        }

        let limited = try run(["library", "assets", pkgURL.path, "--limit", "1", "--json"])
        XCTAssertEqual(limited.status, 0, "stderr: \(limited.stderr)")
        let limitedRows = try rows(limited.stdout)
        XCTAssertLessThanOrEqual(limitedRows.count, 1)
        XCTAssertEqual(limitedRows.count, 1)
    }
}
