import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 698 — `Catalog.keywords(forAsset:)` 读 API + `library asset --json` 携带 `keywords`。
final class AssetKeywords698Tests: XCTestCase {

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
            .appendingPathComponent("photons-asset-keywords-698-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("assetkw.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for id in ["a1", "a2", "k1", "k2"] {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, width, height, rating, flag, color_label,
                                       develop_json, develop_version, render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 12345, 1700000000,
                           ?, 4000, 3000, 4, 'pick', 'red', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-\(id)"])
            }
            // Controlled keyword ids so a missing ORDER BY yields "Travel" before "food" deterministically.
            try db.execute(sql: """
                INSERT INTO keywords(id, name, parent_id) VALUES
                ('ka-travel', 'Travel', NULL), ('kz-food', 'food', NULL)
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

    func testKeywordsForAssetOrderAndEmpty() throws {
        // Existing write API/schema is case-sensitive unique (keywords.name), so dedupe uses exact dup;
        // "Travel" vs "food" still proves NOCASE ordering (binary would put "Travel" before "food").
        XCTAssertEqual(try catalog.addKeywords(["Travel", "food", "Travel"], toAssets: ["a1"]), 2)
        XCTAssertEqual(try catalog.keywords(forAsset: "a1"), ["food", "Travel"])

        XCTAssertEqual(try catalog.removeKeywords(["food"], fromAssets: ["a1"]), 1)
        XCTAssertEqual(try catalog.keywords(forAsset: "a1"), ["Travel"])

        XCTAssertEqual(try catalog.keywords(forAsset: "missing"), [])
        XCTAssertEqual(try catalog.keywords(forAsset: "a2"), [])
    }

    func testCliAssetJsonCarriesKeywords() throws {
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")

        XCTAssertEqual(try catalog.addKeywords(["Travel", "food"], toAssets: ["k1"]), 2)

        let withKeywords = try run(["library", "asset", pkgURL.path, "k1", "--json"])
        XCTAssertEqual(withKeywords.status, 0, "stderr: \(withKeywords.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(withKeywords.stdout.utf8)) as? [String: Any],
            "stdout: \(withKeywords.stdout)")

        XCTAssertEqual(obj["keywords"] as? [String], ["food", "Travel"])
        XCTAssertEqual(obj["id"] as? String, "k1")
        XCTAssertEqual(obj["relPath"] as? String, "k1.jpg")
        XCTAssertEqual(obj["filename"] as? String, "k1.jpg")
        XCTAssertEqual(obj["contentHash"] as? String, "hash-k1")
        XCTAssertEqual(obj["size"] as? Int, 12345)
        XCTAssertEqual(obj["width"] as? Int, 4000)
        XCTAssertEqual(obj["height"] as? Int, 3000)
        XCTAssertEqual(obj["ext"] as? String, "jpg")
        XCTAssertEqual(obj["kind"] as? String, "jpeg")
        XCTAssertEqual(obj["rating"] as? Int, 4)
        XCTAssertEqual(obj["flag"] as? String, "pick")
        XCTAssertEqual(obj["colorLabel"] as? String, "red")

        let empty = try run(["library", "asset", pkgURL.path, "k2", "--json"])
        XCTAssertEqual(empty.status, 0, "stderr: \(empty.stderr)")
        let emptyObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(empty.stdout.utf8)) as? [String: Any],
            "stdout: \(empty.stdout)")
        XCTAssertEqual(emptyObj["keywords"] as? [String], [])

        let missing = try run(["library", "asset", pkgURL.path, "nope", "--json"])
        XCTAssertNotEqual(missing.status, 0)
        XCTAssertTrue((missing.stderr + missing.stdout).contains("no asset with id 'nope'"),
                      "stderr: \(missing.stderr) stdout: \(missing.stdout)")
    }
}
