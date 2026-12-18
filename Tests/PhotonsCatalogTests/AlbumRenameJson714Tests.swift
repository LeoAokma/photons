import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 714 — `photonsctl library album-rename <pkg> <album> <new name> --json` 只输出单行 JSON，
/// 文本模式不变；通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class AlbumRenameJson714Tests: XCTestCase {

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
            .appendingPathComponent("photons-albrename-714-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("albums.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for (id, rel, hash) in [("a1", "a1.jpg", "hash-714-a1"),
                                    ("a2", "a2.jpg", "hash-714-a2")] {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, width, height, capture_time, capture_local_date,
                                       rating, flag, color_label, develop_json, develop_version,
                                       render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 12345, 1700000000,
                           ?, 4000, 3000, '2026-01-02T03:04:05Z', '2026-01-02',
                           0, 'none', 'none', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [id, rel, rel, hash])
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

    private func jsonObject(_ args: [String]) throws -> [String: Any] {
        let result = try run(args)
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
            "stdout: \(result.stdout)")
    }

    private func jsonArray(_ args: [String]) throws -> [Any] {
        let result = try run(args)
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [Any],
            "stdout: \(result.stdout)")
    }

    func testRenameJsonSingleDocument() throws {
        let created = try jsonObject(["library", "album-create", pkgURL.path, "Old", "--json"])
        let id = try XCTUnwrap(created["id"] as? String, "create: \(created)")

        let result = try run(["library", "album-rename", pkgURL.path, "Old", "New", "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
            "stdout: \(result.stdout)")
        XCTAssertEqual(singleLineCount(result.stdout), 1, "stdout: \(result.stdout)")
        XCTAssertEqual(obj["id"] as? String, id)
        XCTAssertEqual(obj["oldName"] as? String, "Old")
        XCTAssertEqual(obj["newName"] as? String, "New")

        let albums = try jsonArray(["library", "albums", pkgURL.path, "--json"])
        let renamed = albums.compactMap { $0 as? [String: Any] }
            .first { ($0["id"] as? String) == id }
        let row = try XCTUnwrap(renamed, "albums: \(albums)")
        XCTAssertEqual(row["name"] as? String, "New")
        XCTAssertEqual(row["id"] as? String, id)
        XCTAssertNotNil(row["parentId"])
        XCTAssertNotNil(row["count"])
        XCTAssertNotNil(row["sort"])
        XCTAssertNotNil(row["createdAt"])
    }

    func testRenameTextMode() throws {
        let created = try jsonObject(["library", "album-create", pkgURL.path, "A2", "--json"])
        let id = try XCTUnwrap(created["id"] as? String, "create: \(created)")

        let result = try run(["library", "album-rename", pkgURL.path, "A2", "B2"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        XCTAssertTrue(result.stdout.contains("renamed    A2 → B2"),
                      "stdout: \(result.stdout)")

        let albums = try jsonArray(["library", "albums", pkgURL.path, "--json"])
        let names = albums.compactMap { ($0 as? [String: Any])?["name"] as? String }
        XCTAssertTrue(names.contains("B2"), "albums: \(albums)")
        let row = try XCTUnwrap(
            albums.compactMap { $0 as? [String: Any] }.first { ($0["id"] as? String) == id })
        XCTAssertEqual(row["name"] as? String, "B2")
    }

    private func singleLineCount(_ stdout: String) -> Int {
        let lines = stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline)
        return lines.count
    }
}
