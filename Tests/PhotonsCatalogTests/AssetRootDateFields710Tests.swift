import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 710 — `photonsctl library asset(s) --json` 追加 `sourceRootId` / `captureLocalDate`，
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class AssetRootDateFields710Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!
    private var catalog: Catalog!
    private let rootId = "r1"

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
            .appendingPathComponent("photons-rootdate-710-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("rootdate.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES(?, 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [rootId, workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, width, height, capture_time, capture_local_date,
                                   rating, flag, color_label, develop_json, develop_version,
                                   render_version, imported_at, deleted)
                VALUES('r1', 'r1', 'r1.jpg', 'r1.jpg', 'jpg', 'jpeg', 12345, 1700000000,
                       'hash-cli-710-r1', 4000, 3000, '2026-12-18T03:04:05Z', '2026-12-18',
                       0, '', '', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                """)
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, width, height, capture_time, capture_local_date,
                                   rating, flag, color_label, develop_json, develop_version,
                                   render_version, imported_at, deleted)
                VALUES('r2', 'r1', 'r2.jpg', 'r2.jpg', 'jpg', 'jpeg', 23456, 1700000001,
                       'hash-cli-710-r2', 6000, 4000, NULL, NULL,
                       0, '', '', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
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

    func testAssetJsonCarriesRootAndDate() throws {
        let withDate = try run(["library", "asset", pkgURL.path, "r1", "--json"])
        XCTAssertEqual(withDate.status, 0, "stderr: \(withDate.stderr)")
        let r1 = try jsonObject(withDate.stdout)
        XCTAssertEqual(r1["sourceRootId"] as? String, rootId)
        XCTAssertEqual(r1["captureLocalDate"] as? String, "2026-12-18")
        XCTAssertNotNil(r1["captureTime"] as? String)
        XCTAssertEqual(r1["relPath"] as? String, "r1.jpg")
        XCTAssertNotNil(r1["missing"])
        XCTAssertNotNil(r1["deleted"])

        let withoutDate = try run(["library", "asset", pkgURL.path, "r2", "--json"])
        XCTAssertEqual(withoutDate.status, 0, "stderr: \(withoutDate.stderr)")
        let r2 = try jsonObject(withoutDate.stdout)
        XCTAssertEqual(r2["sourceRootId"] as? String, rootId)
        XCTAssertEqual(r2["captureLocalDate"] as? String, "")
        XCTAssertNotNil(r2["captureTime"])
        XCTAssertEqual(r2["relPath"] as? String, "r2.jpg")
        XCTAssertNotNil(r2["missing"])
        XCTAssertNotNil(r2["deleted"])
    }

    func testAssetsJsonCarriesRootAndDate() throws {
        let result = try run(["library", "assets", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let rows = try jsonAssets(result.stdout)
        XCTAssertEqual(rows.count, 2, "stdout: \(result.stdout)")
        let byID = Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            (row["id"] as? String).map { ($0, row) }
        })
        XCTAssertEqual(Set(byID.keys), ["r1", "r2"])

        let r1 = try XCTUnwrap(byID["r1"], "stdout: \(result.stdout)")
        XCTAssertEqual(r1["sourceRootId"] as? String, rootId)
        XCTAssertEqual(r1["captureLocalDate"] as? String, "2026-12-18")
        XCTAssertEqual(r1["localDate"] as? String, "2026-12-18")
        XCTAssertNotNil(r1["capture"] as? String)
        XCTAssertEqual(r1["relPath"] as? String, "r1.jpg")
        XCTAssertNotNil(r1["missing"])
        XCTAssertNotNil(r1["deleted"])

        let r2 = try XCTUnwrap(byID["r2"], "stdout: \(result.stdout)")
        XCTAssertEqual(r2["sourceRootId"] as? String, rootId)
        XCTAssertEqual(r2["captureLocalDate"] as? String, "")
        XCTAssertEqual(r2["localDate"] as? String, "")
        XCTAssertEqual(r2["capture"] as? String, "")
        XCTAssertEqual(r2["relPath"] as? String, "r2.jpg")
        XCTAssertNotNil(r2["missing"])
        XCTAssertNotNil(r2["deleted"])
    }
}
