import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 708 — `photonsctl library asset-delete / asset-restore <pkg> <asset-id…>`，
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class AssetDeleteRestore708Tests: XCTestCase {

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
            .appendingPathComponent("photons-delrest-708-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("delrest.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for (index, id) in ["a1", "a2", "a3"].enumerated() {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, width, height, capture_time, capture_local_date,
                                       rating, flag, color_label, develop_json, develop_version,
                                       render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 12345, 1700000000,
                           ?, 4000, 3000, '2026-01-02T03:04:05Z', '2026-01-02',
                           0, '', '', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-cli-708-\(index)"])
            }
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

    private func jsonObject(_ stdout: String) throws -> [String: Any] {
        let data = Data(stdout.utf8)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any],
                             "stdout: \(stdout)")
    }

    private func jsonAssets(_ stdout: String) throws -> [[String: Any]] {
        let data = Data(stdout.utf8)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                             "stdout: \(stdout)")
    }

    func testDeleteAndRestore() throws {
        let deleted = try run(["library", "asset-delete", pkgURL.path, "a1"])
        XCTAssertEqual(deleted.status, 0, "stderr: \(deleted.stderr)")
        let deletedObj = try jsonObject(deleted.stdout)
        XCTAssertEqual(deletedObj["deleted"] as? Int, 1)

        let active = try run(["library", "assets", pkgURL.path, "--json"])
        XCTAssertEqual(active.status, 0, "stderr: \(active.stderr)")
        let activeRows = try jsonAssets(active.stdout)
        XCTAssertFalse(activeRows.contains { $0["id"] as? String == "a1" },
                       "stdout: \(active.stdout)")

        let deletedRows = try run(["library", "assets", pkgURL.path, "--deleted", "--json"])
        XCTAssertEqual(deletedRows.status, 0, "stderr: \(deletedRows.stderr)")
        let deletedAssets = try jsonAssets(deletedRows.stdout)
        let a1Deleted = try XCTUnwrap(deletedAssets.first { $0["id"] as? String == "a1" },
                                      "stdout: \(deletedRows.stdout)")
        XCTAssertEqual(a1Deleted["deleted"] as? Bool, true)

        let detail = try run(["library", "asset", pkgURL.path, "a1", "--json"])
        XCTAssertEqual(detail.status, 0, "stderr: \(detail.stderr)")
        let detailObj = try jsonObject(detail.stdout)
        XCTAssertEqual(detailObj["deleted"] as? Bool, true)

        let restored = try run(["library", "asset-restore", pkgURL.path, "a1"])
        XCTAssertEqual(restored.status, 0, "stderr: \(restored.stderr)")
        let restoredObj = try jsonObject(restored.stdout)
        XCTAssertEqual(restoredObj["restored"] as? Int, 1)

        let afterRestore = try run(["library", "assets", pkgURL.path, "--json"])
        XCTAssertEqual(afterRestore.status, 0, "stderr: \(afterRestore.stderr)")
        let afterRows = try jsonAssets(afterRestore.stdout)
        let a1Restored = try XCTUnwrap(afterRows.first { $0["id"] as? String == "a1" },
                                       "stdout: \(afterRestore.stdout)")
        XCTAssertEqual(a1Restored["deleted"] as? Bool, false)
    }

    func testBulkAndUnknown() throws {
        let bulk = try run(["library", "asset-delete", pkgURL.path, "a2", "a3"])
        XCTAssertEqual(bulk.status, 0, "stderr: \(bulk.stderr)")
        let bulkObj = try jsonObject(bulk.stdout)
        XCTAssertEqual(bulkObj["deleted"] as? Int, 2)

        let list = try run(["library", "assets", pkgURL.path, "--json"])
        XCTAssertEqual(list.status, 0, "stderr: \(list.stderr)")
        let rows = try jsonAssets(list.stdout)
        XCTAssertEqual(rows.map { $0["id"] as? String }, ["a1"])

        let unknown = try run(["library", "asset-delete", pkgURL.path, "a1", "nope"])
        XCTAssertNotEqual(unknown.status, 0)
        XCTAssertTrue((unknown.stderr + unknown.stdout).contains("no asset with id 'nope'"),
                      "stderr: \(unknown.stderr) stdout: \(unknown.stdout)")

        let detail = try run(["library", "asset", pkgURL.path, "a1", "--json"])
        XCTAssertEqual(detail.status, 0, "stderr: \(detail.stderr)")
        let detailObj = try jsonObject(detail.stdout)
        XCTAssertEqual(detailObj["deleted"] as? Bool, false)

        let unknownRestore = try run(["library", "asset-restore", pkgURL.path, "nope"])
        XCTAssertNotEqual(unknownRestore.status, 0)
        XCTAssertTrue((unknownRestore.stderr + unknownRestore.stdout).contains("no asset with id 'nope'"),
                      "stderr: \(unknownRestore.stderr) stdout: \(unknownRestore.stdout)")
    }
}
