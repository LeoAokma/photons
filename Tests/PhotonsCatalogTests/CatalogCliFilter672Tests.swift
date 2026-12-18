import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 672 — `photonsctl library assets` 的 `--keyword` / `--flag` / `--color` 过滤与 `--search` 组合，
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class CatalogCliFilter672Tests: XCTestCase {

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
            .appendingPathComponent("photons-filter-672-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("filter.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        let rows: [(id: String, relPath: String, rating: Int, flag: String, color: String)] = [
            ("a", "Sunset.jpg", 4, "pick", "red"),
            ("b", "night.jpg", 2, "reject", "blue"),
            ("c", "Sunset_2.jpg", 5, "pick", "red"),
        ]
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for row in rows {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, rating, flag, color_label, develop_json,
                                       develop_version, render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 10, 0, ?, ?, ?, ?, '{}', 1, 1,
                           '2026-01-01T00:00:00Z', 0)
                    """, arguments: [row.id, row.relPath, row.relPath, "hash-\(row.id)",
                                     row.rating, row.flag, row.color])
            }
        }
        try catalog.addKeywords(["旅行"], toAssets: ["a"])
        try catalog.addKeywords(["夜景"], toAssets: ["b"])
        try catalog.addKeywords(["旅行", "夜景"], toAssets: ["c"])
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private func run(_ flags: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = photonsctlURL
        process.arguments = ["library", "assets", pkgURL.path, "--json"] + flags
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

    private func relPaths(_ flags: [String],
                          file: StaticString = #filePath, line: UInt = #line) throws -> Set<String> {
        let result = try run(flags)
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)", file: file, line: line)
        let data = Data(result.stdout.utf8)
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            "stdout: \(result.stdout)", file: file, line: line)
        return Set(rows.compactMap { $0["relPath"] as? String })
    }

    func testKeywordFilterOrsSameDimension() throws {
        XCTAssertEqual(try relPaths(["--keyword", "旅行"]), ["Sunset.jpg", "Sunset_2.jpg"])
        XCTAssertEqual(try relPaths(["--keyword", "夜景"]), ["night.jpg", "Sunset_2.jpg"])
        XCTAssertEqual(try relPaths(["--keyword", "旅行", "--keyword", "夜景"]),
                       ["Sunset.jpg", "night.jpg", "Sunset_2.jpg"])
    }

    func testFlagFilter() throws {
        XCTAssertEqual(try relPaths(["--flag", "pick"]), ["Sunset.jpg", "Sunset_2.jpg"])
        XCTAssertEqual(try relPaths(["--flag", "reject"]), ["night.jpg"])
    }

    func testColorFilter() throws {
        XCTAssertEqual(try relPaths(["--color", "red"]), ["Sunset.jpg", "Sunset_2.jpg"])
        XCTAssertEqual(try relPaths(["--color", "blue"]), ["night.jpg"])
    }

    func testSearchCombinesWithFlagColorAndRating() throws {
        XCTAssertEqual(try relPaths(["--search", "sunset", "--flag", "pick", "--color", "red"]),
                       ["Sunset.jpg", "Sunset_2.jpg"])
        XCTAssertEqual(try relPaths(["--search", "sunset", "--rating", "5"]),
                       ["Sunset_2.jpg"])
    }

    func testInvalidFlagAndColorFail() throws {
        let badFlag = try run(["--flag", "maybe"])
        XCTAssertNotEqual(badFlag.status, 0)
        XCTAssertTrue(badFlag.stderr.contains("--flag must be pick or reject"),
                      "stderr: \(badFlag.stderr)")

        let badColor = try run(["--color", "pink"])
        XCTAssertNotEqual(badColor.status, 0)
        XCTAssertTrue((badColor.stderr + badColor.stdout).contains("--color"),
                      "stderr: \(badColor.stderr) stdout: \(badColor.stdout)")
    }
}
