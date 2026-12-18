import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 686 — `Catalog.stats()` / `photonsctl library stats` 纳入 `albums` 与 `saved_filters` 计数。
final class CatalogStats686Tests: XCTestCase {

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
            .appendingPathComponent("photons-stats-686-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("stats.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private func insertAssets() throws {
        let rows: [(id: String, filename: String, ext: String, kind: String)] = [
            ("asset-686-a", "a.dng", "dng", "raw"),
            ("asset-686-b", "b.jpg", "jpg", "jpeg"),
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
                                       render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, ?, ?, 10, 0, ?, 0, '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [row.id, row.filename, row.filename, row.ext, row.kind,
                                     "hash-\(row.id)"])
            }
        }
    }

    func testStatsCountsAlbumsAndSavedFilters() throws {
        let initial = try catalog.stats()
        XCTAssertEqual(initial.albums, 0)
        XCTAssertEqual(initial.savedFilters, 0)

        try insertAssets()
        _ = try catalog.createAlbum(named: "Trip")
        let family = try catalog.createAlbum(named: "Family")
        _ = try catalog.saveNamedFilter(name: "night", filterJSON: "{}")

        let s = try catalog.stats()
        XCTAssertEqual(s.albums, 2)
        XCTAssertEqual(s.savedFilters, 1)
        XCTAssertEqual(s.total, 2)
        XCTAssertEqual(s.keywords, 0)

        _ = try catalog.saveNamedFilter(name: "day", filterJSON: "{}")
        XCTAssertEqual(try catalog.stats().savedFilters, 2)

        _ = try catalog.deleteAlbum(id: family.id)
        XCTAssertEqual(try catalog.stats().albums, 1)

        XCTAssertTrue(try catalog.deleteNamedFilter(name: "night"))
        XCTAssertEqual(try catalog.stats().savedFilters, 1)
    }

    func testCliStatsJsonCarriesNewKeys() throws {
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")

        _ = try catalog.createAlbum(named: "Trip")
        _ = try catalog.saveNamedFilter(name: "night", filterJSON: "{}")

        let result = try run(["library", "stats", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let data = Data(result.stdout.utf8)
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "stdout: \(result.stdout)")

        XCTAssertEqual(obj["albums"] as? Int, 1)
        XCTAssertEqual(obj["savedFilters"] as? Int, 1)
        XCTAssertEqual(obj["assets"] as? Int, 0)
        XCTAssertEqual(obj["deleted"] as? Int, 0)
        XCTAssertEqual(obj["rated"] as? Int, 0)
        XCTAssertEqual(obj["bytes"] as? Int, 0)
        XCTAssertEqual(obj["sessions"] as? Int, 0)
        XCTAssertEqual(obj["keywords"] as? Int, 0)
        XCTAssertNotNil(obj["byKind"])
        XCTAssertNotNil(obj["integrity"])
        XCTAssertNotNil(obj["roots"])
        XCTAssertNotNil(obj["schemaVersion"])

        let text = try run(["library", "stats", pkgURL.path])
        XCTAssertEqual(text.status, 0, "stderr: \(text.stderr)")
        XCTAssertTrue(text.stdout.contains("albums"), "stdout: \(text.stdout)")
        XCTAssertTrue(text.stdout.contains("saved_filters 1"), "stdout: \(text.stdout)")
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
