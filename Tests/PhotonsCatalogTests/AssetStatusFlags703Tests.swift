import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 703 — `library asset --json` 与 `library assets --json` 每行携带 `missing` / `deleted` 状态布尔。
///
/// 夹具状态：
/// - `a1`: `missing = 0, deleted = 0`（正常）
/// - `a2`: `missing = 0, deleted = 1`（软删）
/// - `a3`: `missing = 1, deleted = 0`（缺失）
///
/// 三个状态直接在测试进程内写 SQL 置列，避免 `refreshAvailability()` 的 stat 结果依赖磁盘文件。
final class AssetStatusFlags703Tests: XCTestCase {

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
            .appendingPathComponent("photons-status-703-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("status.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for (id, rating, missing, deleted) in [
                ("a1", 4, 0, 0),
                ("a2", 3, 0, 1),
                ("a3", 2, 1, 0),
            ] {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, width, height, rating, flag, color_label,
                                       develop_json, develop_version, render_version, imported_at,
                                       missing, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 12345, 1700000000,
                           ?, 4000, 3000, ?, 'pick', 'red',
                           '{}', 1, 1, '2026-01-01T00:00:00Z', ?, ?)
                    """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-\(id)", rating, missing, deleted])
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

    private func rows(_ flags: [String],
                      file: StaticString = #filePath, line: UInt = #line) throws -> [[String: Any]] {
        let result = try run(["library", "assets", pkgURL.path, "--json"] + flags)
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)", file: file, line: line)
        let data = Data(result.stdout.utf8)
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            "stdout: \(result.stdout)", file: file, line: line)
    }

    private func byId(_ rows: [[String: Any]]) -> [String: [String: Any]] {
        var map: [String: [String: Any]] = [:]
        for row in rows {
            if let id = row["id"] as? String { map[id] = row }
        }
        return map
    }

    private func assertOldKeysPresent(_ row: [String: Any],
                                      file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(row["id"] as? String, file: file, line: line)
        XCTAssertNotNil(row["relPath"] as? String, file: file, line: line)
        XCTAssertNotNil(row["rating"] as? Int, file: file, line: line)
        XCTAssertNotNil(row["cameraKey"] as? String, file: file, line: line)
        XCTAssertNotNil(row["capture"] as? String, file: file, line: line)
        XCTAssertNotNil(row["localDate"] as? String, file: file, line: line)
        XCTAssertNotNil(row["kind"] as? String, file: file, line: line)
        XCTAssertNotNil(row["filename"] as? String, file: file, line: line)
        XCTAssertNotNil(row["ext"] as? String, file: file, line: line)
        XCTAssertNotNil(row["flag"] as? String, file: file, line: line)
        XCTAssertNotNil(row["colorLabel"] as? String, file: file, line: line)
        XCTAssertNotNil(row["width"] as? Int, file: file, line: line)
        XCTAssertNotNil(row["height"] as? Int, file: file, line: line)
        XCTAssertNotNil(row["keywords"] as? [String], file: file, line: line)
        XCTAssertNotNil(row["albumIds"] as? [String], file: file, line: line)
    }

    func testAssetJsonCarriesStatusFlags() throws {
        let a1Result = try run(["library", "asset", pkgURL.path, "a1", "--json"])
        XCTAssertEqual(a1Result.status, 0, "stderr: \(a1Result.stderr)")
        let a1 = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(a1Result.stdout.utf8)) as? [String: Any],
            "stdout: \(a1Result.stdout)")
        XCTAssertEqual(a1["id"] as? String, "a1")
        XCTAssertEqual(a1["missing"] as? Bool, false)
        XCTAssertEqual(a1["deleted"] as? Bool, false)

        // `Catalog.asset(id:)` fetches by primary key without a `deleted = 0` filter,
        // so the soft-deleted row is reachable through `library asset`.
        let a2 = try catalog.asset(id: "a2")
        XCTAssertNotNil(a2, "expected soft-deleted row to be reachable via catalog.asset(id:)")
        let a2Result = try run(["library", "asset", pkgURL.path, "a2", "--json"])
        XCTAssertEqual(a2Result.status, 0, "stderr: \(a2Result.stderr)")
        let a2Obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(a2Result.stdout.utf8)) as? [String: Any],
            "stdout: \(a2Result.stdout)")
        XCTAssertEqual(a2Obj["id"] as? String, "a2")
        XCTAssertEqual(a2Obj["missing"] as? Bool, false)
        XCTAssertEqual(a2Obj["deleted"] as? Bool, true)
    }

    func testAssetsJsonCarriesStatusFlags() throws {
        let defaultRows = try rows([])
        let defaultMap = byId(defaultRows)
        XCTAssertEqual(Set(defaultMap.keys), ["a1", "a3"])

        let a1 = try XCTUnwrap(defaultMap["a1"])
        XCTAssertEqual(a1["missing"] as? Bool, false)
        XCTAssertEqual(a1["deleted"] as? Bool, false)
        assertOldKeysPresent(a1)

        let a3 = try XCTUnwrap(defaultMap["a3"])
        XCTAssertEqual(a3["missing"] as? Bool, true)
        XCTAssertEqual(a3["deleted"] as? Bool, false)
        assertOldKeysPresent(a3)

        let deletedRows = try rows(["--deleted"])
        let deletedMap = byId(deletedRows)
        XCTAssertEqual(Set(deletedMap.keys), ["a1", "a2", "a3"])

        let a2 = try XCTUnwrap(deletedMap["a2"])
        XCTAssertEqual(a2["deleted"] as? Bool, true)
        XCTAssertEqual(a2["missing"] as? Bool, false)
        assertOldKeysPresent(a2)

        let a1WithDeleted = try XCTUnwrap(deletedMap["a1"])
        XCTAssertEqual(a1WithDeleted["deleted"] as? Bool, false)
        XCTAssertEqual(a1WithDeleted["missing"] as? Bool, false)
        assertOldKeysPresent(a1WithDeleted)

        let a3WithDeleted = try XCTUnwrap(deletedMap["a3"])
        XCTAssertEqual(a3WithDeleted["deleted"] as? Bool, false)
        XCTAssertEqual(a3WithDeleted["missing"] as? Bool, true)
        assertOldKeysPresent(a3WithDeleted)
    }
}
