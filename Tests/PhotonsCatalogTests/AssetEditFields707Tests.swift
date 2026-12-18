import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 707 — `library asset(s) --json` 追加 quickHash / developVersion / historyEnd / editTime。
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class AssetEditFields707Tests: XCTestCase {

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
            .appendingPathComponent("photons-edit-fields-707-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("edit.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, quick_hash, width, height, rating, flag, color_label,
                                   develop_json, develop_version, history_end, edit_time,
                                   render_version, imported_at, deleted)
                VALUES('e1', 'r1', 'e1.jpg', 'e1.jpg', 'jpg', 'jpeg', 1000, 1700000000,
                       'hash-e1', 'qh-e1', 4000, 3000, 3, 'pick', 'red',
                       '{}', 3, 2, '2026-12-18T10:00:00Z', 1, '2026-01-01T00:00:00Z', 0)
                """)
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, quick_hash, width, height, rating, flag, color_label,
                                   develop_json, edit_time, render_version, imported_at, deleted)
                VALUES('e2', 'r1', 'e2.dng', 'e2.dng', 'dng', 'raw', 2000, 1700000001,
                       'hash-e2', NULL, 6000, 4000, 0, NULL, NULL,
                       '{}', NULL, 1, '2026-01-01T00:00:00Z', 0)
                """)
            // Assert actual schema defaults used by e2 rather than assuming them.
            let e2Row = try Row.fetchOne(db, sql: """
                SELECT develop_version, history_end FROM assets WHERE id = 'e2'
                """)
            let developVersion: Int = e2Row?["develop_version"] ?? -1
            let historyEnd: Int = e2Row?["history_end"] ?? -1
            XCTAssertEqual(developVersion, 1)
            XCTAssertEqual(historyEnd, 0)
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

    private func assertEditFields(_ obj: [String: Any],
                                  quickHash: String,
                                  developVersion: Int,
                                  historyEnd: Int,
                                  editTime: String,
                                  file: StaticString = #filePath,
                                  line: UInt = #line) {
        XCTAssertEqual(obj["quickHash"] as? String, quickHash, file: file, line: line)
        XCTAssertEqual(obj["developVersion"] as? Int, developVersion, file: file, line: line)
        XCTAssertEqual(obj["historyEnd"] as? Int, historyEnd, file: file, line: line)
        XCTAssertEqual(obj["editTime"] as? String, editTime, file: file, line: line)
    }

    func testAssetJsonCarriesEditFields() throws {
        let e1Result = try run(["library", "asset", pkgURL.path, "e1", "--json"])
        XCTAssertEqual(e1Result.status, 0, "stderr: \(e1Result.stderr)")
        let e1 = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(e1Result.stdout.utf8)) as? [String: Any],
            "stdout: \(e1Result.stdout)")
        assertEditFields(e1, quickHash: "qh-e1", developVersion: 3, historyEnd: 2,
                         editTime: "2026-12-18T10:00:00Z")
        // Existing keys remain.
        XCTAssertEqual(e1["id"] as? String, "e1")
        XCTAssertEqual(e1["relPath"] as? String, "e1.jpg")
        XCTAssertEqual(e1["filename"] as? String, "e1.jpg")
        XCTAssertEqual(e1["contentHash"] as? String, "hash-e1")
        XCTAssertEqual(e1["rating"] as? Int, 3)
        XCTAssertEqual(e1["flag"] as? String, "pick")
        XCTAssertEqual(e1["colorLabel"] as? String, "red")
        XCTAssertEqual(e1["width"] as? Int, 4000)
        XCTAssertEqual(e1["height"] as? Int, 3000)
        XCTAssertNotNil(e1["keywords"])
        XCTAssertNotNil(e1["albumIds"])
        XCTAssertNotNil(e1["stackId"])
        XCTAssertNotNil(e1["stackRank"])

        let e2Result = try run(["library", "asset", pkgURL.path, "e2", "--json"])
        XCTAssertEqual(e2Result.status, 0, "stderr: \(e2Result.stderr)")
        let e2 = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(e2Result.stdout.utf8)) as? [String: Any],
            "stdout: \(e2Result.stdout)")
        assertEditFields(e2, quickHash: "", developVersion: 1, historyEnd: 0, editTime: "")
        XCTAssertEqual(e2["id"] as? String, "e2")
        XCTAssertEqual(e2["contentHash"] as? String, "hash-e2")
    }

    func testAssetsJsonCarriesEditFields() throws {
        let result = try run(["library", "assets", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let parsed = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]],
            "stdout: \(result.stdout)")
        XCTAssertEqual(parsed.count, 2, "stdout: \(result.stdout)")

        var byID: [String: [String: Any]] = [:]
        for row in parsed {
            if let id = row["id"] as? String {
                byID[id] = row
            }
        }
        XCTAssertEqual(Set(byID.keys), ["e1", "e2"])

        let e1 = try XCTUnwrap(byID["e1"], "missing e1")
        assertEditFields(e1, quickHash: "qh-e1", developVersion: 3, historyEnd: 2,
                         editTime: "2026-12-18T10:00:00Z")
        XCTAssertEqual(e1["relPath"] as? String, "e1.jpg")
        XCTAssertEqual(e1["rating"] as? Int, 3)
        XCTAssertEqual(e1["filename"] as? String, "e1.jpg")
        XCTAssertEqual(e1["ext"] as? String, "jpg")
        XCTAssertEqual(e1["kind"] as? String, "jpeg")
        XCTAssertEqual(e1["flag"] as? String, "pick")

        let e2 = try XCTUnwrap(byID["e2"], "missing e2")
        assertEditFields(e2, quickHash: "", developVersion: 1, historyEnd: 0, editTime: "")
        XCTAssertEqual(e2["relPath"] as? String, "e2.dng")
        XCTAssertEqual(e2["rating"] as? Int, 0)
        XCTAssertEqual(e2["filename"] as? String, "e2.dng")
        XCTAssertEqual(e2["ext"] as? String, "dng")
        XCTAssertEqual(e2["kind"] as? String, "raw")
        XCTAssertEqual(e2["flag"] as? String, "")
    }
}
