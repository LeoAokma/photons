import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 716 — `CatalogHealth.missingAssets` 统计活资产中 `missing != 0` 的行，
/// 并接入 `photonsctl maintain` 的 JSON/文本输出。
final class CatalogHealthMissing716Tests: XCTestCase {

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
            .appendingPathComponent("photons-health-716-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("health.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)
        try seedFixture()
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private func insertAsset(_ db: Database, id: String, missing: Int, deleted: Int) throws {
        try db.execute(sql: """
            INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                               content_hash, develop_json, develop_version,
                               render_version, imported_at, deleted, missing)
            VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 10, 0, ?, '{}', 1, 1, '2026-01-01T00:00:00Z', ?, ?)
            """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-\(id)", deleted, missing])
    }

    private func seedFixture() throws {
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try insertAsset(db, id: "a", missing: 0, deleted: 0)
            try insertAsset(db, id: "b", missing: 1, deleted: 0)
            try insertAsset(db, id: "c", missing: 1, deleted: 1)
        }
    }

    func testHealthMissingCountsLiveMissing() throws {
        let h = try catalog.health()
        XCTAssertEqual(h.missingAssets, 1)
        XCTAssertEqual(h.liveAssets, 2)
        XCTAssertEqual(h.deletedAssets, 1)
    }

    func testMaintainJsonAndText() throws {
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")

        let json = try run(["maintain", pkgURL.path, "--json"])
        XCTAssertEqual(json.status, 0, "stderr: \(json.stderr)")
        let data = Data(json.stdout.utf8)
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "stdout: \(json.stdout)")

        XCTAssertEqual(obj["missing_assets"] as? Int, 1)
        XCTAssertEqual(obj["assets"] as? Int, 2)
        XCTAssertEqual(obj["deleted_assets"] as? Int, 1)
        XCTAssertEqual(obj["histograms"] as? Int, 0)
        XCTAssertEqual(obj["saved_filters"] as? Int, 0)

        let text = try run(["maintain", pkgURL.path])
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
