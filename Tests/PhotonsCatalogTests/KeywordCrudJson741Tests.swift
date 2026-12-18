import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 741 — `library keyword-rename` / `library keyword-delete --json` 回显涉及的名称。
final class KeywordCrudJson741Tests: XCTestCase {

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
            .appendingPathComponent("photons-keyword-json-741-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("keywordjson.\(LibraryLayout.packageExtension)")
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
        let data = Data(text.utf8)
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "stdout: \(text)")
    }

    private func keywordsRows() throws -> [[String: Any]] {
        let result = try run(["library", "keywords", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let data = Data(result.stdout.utf8)
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            "stdout: \(result.stdout)")
    }

    func testRenameJsonCarriesOldNew() throws {
        let add = try run(["library", "keyword-add", pkgURL.path, "Food", "k1", "--json"])
        XCTAssertEqual(add.status, 0, "stderr: \(add.stderr)")

        let before = try keywordsRows()
        let food = try XCTUnwrap(before.first { ($0["name"] as? String) == "Food" })
        let foodId = try XCTUnwrap(food["id"] as? String)

        let rename = try run(["library", "keyword-rename", pkgURL.path, "Food", "Meal", "--json"])
        XCTAssertEqual(rename.status, 0, "stderr: \(rename.stderr)")
        let obj = try jsonObject(rename.stdout)
        XCTAssertEqual(obj["renamed"] as? Bool, true)
        XCTAssertEqual(obj["oldName"] as? String, "Food")
        XCTAssertEqual(obj["newName"] as? String, "Meal")

        let after = try keywordsRows()
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.first?["name"] as? String, "Meal")
        XCTAssertEqual(after.first?["id"] as? String, foodId)

        let missing = try run(["library", "keyword-rename", pkgURL.path, "Nope", "X", "--json"])
        XCTAssertEqual(missing.status, 0, "stderr: \(missing.stderr)")
        let missingObj = try jsonObject(missing.stdout)
        XCTAssertEqual(missingObj["renamed"] as? Bool, false)
        XCTAssertEqual(missingObj["oldName"] as? String, "Nope")
        XCTAssertEqual(missingObj["newName"] as? String, "X")
    }

    func testDeleteJsonCarriesName() throws {
        let add = try run(["library", "keyword-add", pkgURL.path, "Meal", "k1", "--json"])
        XCTAssertEqual(add.status, 0, "stderr: \(add.stderr)")

        let delete = try run(["library", "keyword-delete", pkgURL.path, "Meal", "--json"])
        XCTAssertEqual(delete.status, 0, "stderr: \(delete.stderr)")
        let obj = try jsonObject(delete.stdout)
        XCTAssertEqual(obj["deleted"] as? Bool, true)
        XCTAssertEqual(obj["name"] as? String, "Meal")

        let after = try keywordsRows()
        XCTAssertTrue(after.isEmpty, "stdout: \(after)")

        let missing = try run(["library", "keyword-delete", pkgURL.path, "Nope", "--json"])
        XCTAssertEqual(missing.status, 0, "stderr: \(missing.stderr)")
        let missingObj = try jsonObject(missing.stdout)
        XCTAssertEqual(missingObj["deleted"] as? Bool, false)
        XCTAssertEqual(missingObj["name"] as? String, "Nope")
    }
}
