import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 682 — `photonsctl library asset <pkg> <id> [--json]` 单资产详情查询，
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class CatalogCliAsset682Tests: XCTestCase {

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
            .appendingPathComponent("photons-asset-682-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("asset.\(LibraryLayout.packageExtension)")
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
                VALUES('asset-682', 'r1', 'a.jpg', 'a.jpg', 'jpg', 'jpeg', 12345, 1700000000,
                       'hash-cli-682', 4000, 3000, '2026-01-02T03:04:05Z', '2026-01-02',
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

    func testAssetJsonReturnsAllFields() throws {
        let result = try run(["library", "asset", pkgURL.path, "asset-682", "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let data = Data(result.stdout.utf8)
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "stdout: \(result.stdout)")

        XCTAssertEqual(obj["id"] as? String, "asset-682")
        XCTAssertEqual(obj["filename"] as? String, "a.jpg")
        XCTAssertEqual(obj["relPath"] as? String, "a.jpg")
        XCTAssertEqual(obj["rating"] as? Int, 4)
        XCTAssertEqual(obj["width"] as? Int, 4000)
        XCTAssertEqual(obj["height"] as? Int, 3000)
        XCTAssertEqual(obj["contentHash"] as? String, "hash-cli-682")
        XCTAssertEqual(obj["size"] as? Int, 12345)
        XCTAssertEqual(obj["flag"] as? String, "pick")
        XCTAssertEqual(obj["colorLabel"] as? String, "red")
        XCTAssertEqual(obj["ext"] as? String, "jpg")
        XCTAssertEqual(obj["kind"] as? String, "jpeg")
        let captureTime = try XCTUnwrap(obj["captureTime"] as? String)
        XCTAssertTrue(captureTime.contains("2026-01-02"), "captureTime: \(captureTime)")
    }

    func testAssetTextAndMissingId() throws {
        let text = try run(["library", "asset", pkgURL.path, "asset-682"])
        XCTAssertEqual(text.status, 0, "stderr: \(text.stderr)")
        XCTAssertTrue(text.stdout.contains("id"), "stdout: \(text.stdout)")
        XCTAssertTrue(text.stdout.contains("filename  a.jpg"), "stdout: \(text.stdout)")
        XCTAssertTrue(text.stdout.contains("contentHash  hash-cli-682"), "stdout: \(text.stdout)")

        let missing = try run(["library", "asset", pkgURL.path, "nope"])
        XCTAssertNotEqual(missing.status, 0)
        XCTAssertTrue((missing.stderr + missing.stdout).contains("no asset with id 'nope'"),
                      "stderr: \(missing.stderr) stdout: \(missing.stdout)")

        let usage = try run(["library", "asset", pkgURL.path])
        XCTAssertNotEqual(usage.status, 0)
        XCTAssertTrue((usage.stderr + usage.stdout).contains("library asset <pkg> <id>"),
                      "stderr: \(usage.stderr) stdout: \(usage.stdout)")
    }
}
