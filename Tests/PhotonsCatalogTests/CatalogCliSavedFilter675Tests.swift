import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 675 — `photonsctl library assets --saved-filter <name>` 按保存筛选（643/648）列出照片，
/// 并与其它 CLI 过滤条件 AND 叠加。通过真正运行 `.build/debug/photonsctl` 验证。
final class CatalogCliSavedFilter675Tests: XCTestCase {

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
            .appendingPathComponent("photons-saved-filter-675-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("saved-filter.\(LibraryLayout.packageExtension)")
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
        try catalog.addKeywords(["旅行"], toAssets: ["a", "c"])
        try catalog.addKeywords(["夜景"], toAssets: ["b"])
        try catalog.saveNamedFilter(
            name: "四星旅行",
            filterJSON: #"{"version":1,"slots":[{"dimension":"keyword","values":["旅行"]}]}"#)
        try catalog.saveNamedFilter(
            name: "Night",
            filterJSON: #"{"version":1,"slots":[{"dimension":"keyword","values":["夜景"]}]}"#)
        try catalog.saveNamedFilter(
            name: "四星评级",
            filterJSON: #"{"version":1,"slots":[{"dimension":"rating","values":["4"]}]}"#)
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

    private func rows(_ flags: [String],
                      file: StaticString = #filePath, line: UInt = #line) throws -> [[String: Any]] {
        let result = try run(flags)
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)", file: file, line: line)
        let data = Data(result.stdout.utf8)
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            "stdout: \(result.stdout)", file: file, line: line)
    }

    private func relPaths(_ flags: [String],
                          file: StaticString = #filePath, line: UInt = #line) throws -> Set<String> {
        Set(try rows(flags, file: file, line: line).compactMap { $0["relPath"] as? String })
    }

    func testSavedFilterByNameListsMatchingAssets() throws {
        XCTAssertEqual(try relPaths(["--saved-filter", "四星旅行"]),
                       ["Sunset.jpg", "Sunset_2.jpg"])
        XCTAssertEqual(try relPaths(["--saved-filter", "night"]), ["night.jpg"])
        XCTAssertEqual(try relPaths(["--saved-filter", "NIGHT"]), ["night.jpg"])
        XCTAssertEqual(try relPaths(["--saved-filter", "四星评级"]), ["Sunset.jpg"])
    }

    func testSavedFilterCombinesWithOtherCliFilters() throws {
        XCTAssertEqual(try relPaths(["--saved-filter", "四星旅行", "--rating", "5"]),
                       ["Sunset_2.jpg"])
        let limited = try rows(["--saved-filter", "四星旅行", "--limit", "1"])
        XCTAssertEqual(limited.count, 1)
    }

    func testErrorsForMissingOrMalformedSavedFilter() throws {
        let missing = try run(["--saved-filter", "不存在"])
        XCTAssertNotEqual(missing.status, 0)
        XCTAssertTrue((missing.stderr + missing.stdout).contains("no saved filter named '不存在'"),
                      "stderr: \(missing.stderr) stdout: \(missing.stdout)")

        try catalog.saveNamedFilter(name: "坏", filterJSON: "not json")
        let malformed = try run(["--saved-filter", "坏"])
        XCTAssertNotEqual(malformed.status, 0)
        XCTAssertTrue((malformed.stderr + malformed.stdout).contains("is not decodable"),
                      "stderr: \(malformed.stderr) stdout: \(malformed.stdout)")

        try catalog.saveNamedFilter(
            name: "未来版本",
            filterJSON: #"{"version":2,"slots":[{"dimension":"keyword","values":["旅行"]}]}"#)
        let future = try run(["--saved-filter", "未来版本"])
        XCTAssertNotEqual(future.status, 0)
        XCTAssertTrue((future.stderr + future.stdout).contains("is not decodable"),
                      "stderr: \(future.stderr) stdout: \(future.stdout)")
    }
}
