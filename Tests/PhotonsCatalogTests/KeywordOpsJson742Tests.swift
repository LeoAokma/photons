import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 742 — `library keyword-add/remove/set --json` 回显操作对象（`keyword` / `assetId`）。
final class KeywordOpsJson742Tests: XCTestCase {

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
            .appendingPathComponent("photons-keyword-ops-742-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("keywordops.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, imported_at, deleted)
                VALUES('k1', 'r1', 'k1.jpg', 'k1.jpg', 'jpg', 'jpeg', 10, 0,
                       'hash-k1', '2026-01-01T00:00:00Z', 0)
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

    private func jsonObject(_ text: String) throws -> [String: Any] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(lines.count, 1, "expected single-line JSON, stdout: \(text)")
        let data = Data(text.utf8)
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "stdout: \(text)")
    }

    func testAddRemoveJsonCarryKeyword() throws {
        let add = try run(["library", "keyword-add", pkgURL.path, "Food", "k1", "--json"])
        XCTAssertEqual(add.status, 0, "stderr: \(add.stderr)")
        let addObj = try jsonObject(add.stdout)
        XCTAssertEqual(addObj["added"] as? Int, 1)
        XCTAssertEqual(addObj["keyword"] as? String, "Food")

        let remove = try run(["library", "keyword-remove", pkgURL.path, "Food", "k1", "--json"])
        XCTAssertEqual(remove.status, 0, "stderr: \(remove.stderr)")
        let removeObj = try jsonObject(remove.stdout)
        XCTAssertEqual(removeObj["removed"] as? Int, 1)
        XCTAssertEqual(removeObj["keyword"] as? String, "Food")

        let again = try run(["library", "keyword-remove", pkgURL.path, "Food", "k1", "--json"])
        XCTAssertEqual(again.status, 0, "stderr: \(again.stderr)")
        let againObj = try jsonObject(again.stdout)
        XCTAssertEqual(againObj["removed"] as? Int, 0)
        XCTAssertEqual(againObj["keyword"] as? String, "Food")
    }

    func testSetJsonCarriesAssetId() throws {
        let set = try run(["library", "keyword-set", pkgURL.path, "k1", "Food", "Meal", "--json"])
        XCTAssertEqual(set.status, 0, "stderr: \(set.stderr)")
        let setObj = try jsonObject(set.stdout)
        XCTAssertEqual(setObj["count"] as? Int, 2)
        XCTAssertEqual(setObj["assetId"] as? String, "k1")

        let asset = try run(["library", "asset", pkgURL.path, "k1", "--json"])
        XCTAssertEqual(asset.status, 0, "stderr: \(asset.stderr)")
        let assetObj = try jsonObject(asset.stdout)
        XCTAssertEqual(assetObj["keywords"] as? [String], ["Food", "Meal"])
    }
}
