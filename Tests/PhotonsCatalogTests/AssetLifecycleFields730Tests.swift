import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 730 — `library asset(s) --json` 追加 `renderVersion` / `importedAt` / `checkedAt`（nil → ""）。
final class AssetLifecycleFields730Tests: XCTestCase {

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
            .appendingPathComponent("photons-lifecycle-730-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("life.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   quick_hash, content_hash, width, height, rating, flag, color_label,
                                   develop_json, develop_version, render_version, imported_at,
                                   checked_at, deleted)
                VALUES('l1', 'r1', 'l1.jpg', 'l1.jpg', 'jpg', 'jpeg', 100, 1700000000,
                       'quick-l1', 'hash-l1', 4000, 3000, 3, 'pick', 'green',
                       '{}', 2, 4, '2026-09-01T00:00:00Z', '2026-12-18T00:00:00Z', 0)
                """)
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   quick_hash, content_hash, width, height, rating, flag, color_label,
                                   develop_json, develop_version, imported_at, deleted)
                VALUES('l2', 'r1', 'l2.jpg', 'l2.jpg', 'jpg', 'jpeg', 200, 1700000001,
                       'quick-l2', 'hash-l2', 6000, 4000, 0, NULL, NULL,
                       '{}', 1, '2026-02-02T00:00:00Z', 0)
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

    func testAssetJsonCarriesLifecycleFields() throws {
        let l1Result = try run(["library", "asset", pkgURL.path, "l1", "--json"])
        XCTAssertEqual(l1Result.status, 0, "stderr: \(l1Result.stderr)")
        let l1 = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(l1Result.stdout.utf8)) as? [String: Any],
            "stdout: \(l1Result.stdout)")
        XCTAssertEqual(l1["renderVersion"] as? Int, 4)
        XCTAssertEqual(l1["importedAt"] as? String, "2026-09-01T00:00:00Z")
        XCTAssertEqual(l1["checkedAt"] as? String, "2026-12-18T00:00:00Z")
        // 既有键仍在
        XCTAssertEqual(l1["id"] as? String, "l1")
        XCTAssertEqual(l1["quickHash"] as? String, "quick-l1")
        XCTAssertEqual(l1["developVersion"] as? Int, 2)
        XCTAssertNotNil(l1["editTime"])
        XCTAssertNotNil(l1["historyEnd"])
        XCTAssertNotNil(l1["size"])
        XCTAssertNotNil(l1["mtime"])

        let l2Result = try run(["library", "asset", pkgURL.path, "l2", "--json"])
        XCTAssertEqual(l2Result.status, 0, "stderr: \(l2Result.stderr)")
        let l2 = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(l2Result.stdout.utf8)) as? [String: Any],
            "stdout: \(l2Result.stdout)")
        XCTAssertEqual(l2["checkedAt"] as? String, "")
        XCTAssertEqual(l2["renderVersion"] as? Int, 1)
        XCTAssertEqual(l2["importedAt"] as? String, "2026-02-02T00:00:00Z")
        XCTAssertEqual(l2["quickHash"] as? String, "quick-l2")
        XCTAssertNotNil(l2["editTime"])
    }

    func testAssetsJsonCarriesLifecycleFields() throws {
        let result = try run(["library", "assets", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]],
            "stdout: \(result.stdout)")
        var byId: [String: [String: Any]] = [:]
        for row in rows {
            if let id = row["id"] as? String { byId[id] = row }
        }
        XCTAssertEqual(Set(byId.keys), ["l1", "l2"])

        let l1 = try XCTUnwrap(byId["l1"], "missing l1")
        XCTAssertEqual(l1["renderVersion"] as? Int, 4)
        XCTAssertEqual(l1["importedAt"] as? String, "2026-09-01T00:00:00Z")
        XCTAssertEqual(l1["checkedAt"] as? String, "2026-12-18T00:00:00Z")
        XCTAssertEqual(l1["quickHash"] as? String, "quick-l1")
        XCTAssertEqual(l1["developVersion"] as? Int, 2)
        XCTAssertNotNil(l1["editTime"])
        XCTAssertNotNil(l1["historyEnd"])

        let l2 = try XCTUnwrap(byId["l2"], "missing l2")
        XCTAssertEqual(l2["renderVersion"] as? Int, 1)
        XCTAssertEqual(l2["importedAt"] as? String, "2026-02-02T00:00:00Z")
        XCTAssertEqual(l2["checkedAt"] as? String, "")
        XCTAssertEqual(l2["quickHash"] as? String, "quick-l2")
        XCTAssertNotNil(l2["editTime"])
    }
}
