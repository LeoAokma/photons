import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 699 — `Catalog.keywords(forAssets:)` 批量读 + `library assets --json` 每行携带 `keywords`。
final class CatalogCliAssetsKeywords699Tests: XCTestCase {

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
            .appendingPathComponent("photons-assets-kw-699-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("assetskw.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for (id, rating) in [("k1", 5), ("k2", 3), ("k3", 1)] {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, width, height, rating, flag, color_label,
                                       develop_json, develop_version, render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 12345, 1700000000,
                           ?, 4000, 3000, ?, 'pick', 'red', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-\(id)", rating])
            }
        }

        try catalog.addKeywords(["Travel", "food"], toAssets: ["k1"])
        try catalog.addKeywords(["Street"], toAssets: ["k2"])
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

    private func byId(_ rows: [[String: Any]],
                      file: StaticString = #filePath, line: UInt = #line) throws -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for row in rows {
            if let id = row["id"] as? String { out[id] = row }
        }
        return out
    }

    func testAssetsJsonCarriesKeywords() throws {
        let rows = try rows([])
        XCTAssertEqual(rows.count, 3)
        let map = try byId(rows)
        XCTAssertEqual(Set(map.keys), ["k1", "k2", "k3"])

        let k1 = try XCTUnwrap(map["k1"])
        XCTAssertEqual(k1["keywords"] as? [String], ["food", "Travel"])
        XCTAssertEqual(k1["relPath"] as? String, "k1.jpg")
        XCTAssertEqual(k1["filename"] as? String, "k1.jpg")
        XCTAssertEqual(k1["ext"] as? String, "jpg")
        XCTAssertEqual(k1["kind"] as? String, "jpeg")
        XCTAssertEqual(k1["rating"] as? Int, 5)
        XCTAssertEqual(k1["flag"] as? String, "pick")
        XCTAssertEqual(k1["colorLabel"] as? String, "red")
        XCTAssertEqual(k1["width"] as? Int, 4000)
        XCTAssertEqual(k1["height"] as? Int, 3000)

        let k2 = try XCTUnwrap(map["k2"])
        XCTAssertEqual(k2["keywords"] as? [String], ["Street"])
        XCTAssertEqual(k2["rating"] as? Int, 3)
        XCTAssertEqual(k2["relPath"] as? String, "k2.jpg")

        let k3 = try XCTUnwrap(map["k3"])
        XCTAssertEqual(k3["keywords"] as? [String], [])
        XCTAssertEqual(k3["rating"] as? Int, 1)
        XCTAssertEqual(k3["relPath"] as? String, "k3.jpg")
    }

    func testFilteredAndSortedRowsKeepKeywords() throws {
        let filtered = try rows(["--rating", "5"])
        XCTAssertEqual(filtered.count, 1)
        let fk1 = try XCTUnwrap(filtered.first)
        XCTAssertEqual(fk1["id"] as? String, "k1")
        XCTAssertEqual(fk1["keywords"] as? [String], ["food", "Travel"])

        let sorted = try rows(["--sort", "rating"])
        XCTAssertEqual(sorted.map { $0["id"] as? String ?? "" }, ["k1", "k2", "k3"])
        XCTAssertEqual(sorted[0]["keywords"] as? [String], ["food", "Travel"])
        XCTAssertEqual(sorted[1]["keywords"] as? [String], ["Street"])
        XCTAssertEqual(sorted[2]["keywords"] as? [String], [])
    }

    func testKeywordsForAssetsApi() throws {
        let all = try catalog.keywords(forAssets: ["k1", "k2", "k3", "missing", "k1"])
        XCTAssertEqual(Set(all.keys), ["k1", "k2", "k3", "missing"])
        XCTAssertEqual(all["k1"], ["food", "Travel"])
        XCTAssertEqual(all["k2"], ["Street"])
        XCTAssertEqual(all["k3"], [])
        XCTAssertEqual(all["missing"], [])
        XCTAssertEqual(try catalog.keywords(forAssets: []), [:])
    }
}
