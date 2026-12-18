import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 695 — `photonsctl library assets --since` 必须校验 `YYYY-MM-DD` 合法日历日期。
final class CatalogCliSince695Tests: XCTestCase {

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
            .appendingPathComponent("photons-since-695-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("since.\(LibraryLayout.packageExtension)")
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
                VALUES('asset-695-a', 'r1', 'a.jpg', 'a.jpg', 'jpg', 'jpeg', 12345, 1700000000,
                       'hash-cli-695-a', 4000, 3000, '2026-02-15T03:04:05Z', '2026-02-15',
                       4, 'pick', 'red', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                """)
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, width, height, capture_time, capture_local_date,
                                   rating, flag, color_label, develop_json, develop_version,
                                   render_version, imported_at, deleted)
                VALUES('asset-695-b', 'r1', 'b.jpg', 'b.jpg', 'jpg', 'jpeg', 23456, 1700000001,
                       'hash-cli-695-b', 4000, 3000, '2026-03-01T03:04:05Z', '2026-03-01',
                       4, 'pick', 'red', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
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

    private func assetsSince(_ since: String) throws -> (status: Int32, stdout: String, stderr: String) {
        try run(["library", "assets", pkgURL.path, "--since", since, "--json"])
    }

    func testRejectsInvalidDates() throws {
        let bad = [
            "2026-13-01",
            "2026-02-30",
            "2026-00-10",
            "2026-01-32",
            "2026-1-01",
            "26-01-01",
            "2026/03/01",
            "abc",
            "2026-03-01T00",
        ]
        for value in bad {
            let result = try assetsSince(value)
            XCTAssertNotEqual(result.status, 0, "--since \(value) should fail")
            XCTAssertTrue((result.stderr + result.stdout).contains("--since expects a date as YYYY-MM-DD"),
                          "--since \(value) output: \(result.stderr) \(result.stdout)")
        }
    }

    func testValidDatesFilter() throws {
        let march = try assetsSince("2026-03-01")
        XCTAssertEqual(march.status, 0, "stderr: \(march.stderr)")
        let marchRows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(march.stdout.utf8)) as? [[String: Any]],
            "stdout: \(march.stdout)")
        XCTAssertEqual(marchRows.count, 1)
        XCTAssertEqual(marchRows.first?["localDate"] as? String, "2026-03-01")

        let feb = try assetsSince("2026-02-15")
        XCTAssertEqual(feb.status, 0, "stderr: \(feb.stderr)")
        let febRows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(feb.stdout.utf8)) as? [[String: Any]],
            "stdout: \(feb.stdout)")
        XCTAssertEqual(febRows.count, 2)

        let april = try assetsSince("2026-04-01")
        XCTAssertEqual(april.status, 0, "stderr: \(april.stderr)")
        XCTAssertEqual(april.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "[]")

        let leap = try assetsSince("2024-02-29")
        XCTAssertEqual(leap.status, 0, "stderr: \(leap.stderr)")
        let leapRows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(leap.stdout.utf8)) as? [[String: Any]],
            "stdout: \(leap.stdout)")
        XCTAssertEqual(leapRows.count, 2)
    }
}
