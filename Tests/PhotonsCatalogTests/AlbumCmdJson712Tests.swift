import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 712 — `photonsctl library album-add / album-remove --json` 只输出单行 JSON，
/// 不混入人类文本 note；通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class AlbumCmdJson712Tests: XCTestCase {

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
            .appendingPathComponent("photons-albjson-712-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("albums.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for (id, rel, hash) in [("a1", "a1.jpg", "hash-712-a1"),
                                    ("a2", "a2.jpg", "hash-712-a2")] {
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

    func testAlbumAddJsonIsSingleDocument() throws {
        let album = try catalog.createAlbum(named: "Alb")

        let result = try run(["library", "album-add", pkgURL.path, "Alb", "a1", "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
            "stdout: \(result.stdout)")

        XCTAssertEqual(obj["album"] as? String, album.id)
        XCTAssertEqual(obj["changed"] as? Int, 1)
        XCTAssertEqual(obj["count"] as? Int, 1)

        let trimmedLines = result.stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline)
        XCTAssertEqual(trimmedLines.count, 1, "stdout: \(result.stdout)")
    }

    func testAlbumRemoveJsonAndTextMode() throws {
        _ = try catalog.createAlbum(named: "Alb")

        let added = try run(["library", "album-add", pkgURL.path, "Alb", "a1", "a2"])
        XCTAssertEqual(added.status, 0, "stderr: \(added.stderr)")
        XCTAssertTrue(added.stdout.contains("added"), "stdout: \(added.stdout)")
        XCTAssertTrue(added.stdout.contains("now 2"), "stdout: \(added.stdout)")

        let removedJson = try run(["library", "album-remove", pkgURL.path, "Alb", "a1", "--json"])
        XCTAssertEqual(removedJson.status, 0, "stderr: \(removedJson.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(removedJson.stdout.utf8)) as? [String: Any],
            "stdout: \(removedJson.stdout)")
        XCTAssertEqual(obj["changed"] as? Int, 1)
        XCTAssertEqual(obj["count"] as? Int, 1)

        let removedText = try run(["library", "album-remove", pkgURL.path, "Alb", "a2"])
        XCTAssertEqual(removedText.status, 0, "stderr: \(removedText.stderr)")
        XCTAssertTrue(removedText.stdout.contains("removed"), "stdout: \(removedText.stdout)")
        XCTAssertTrue(removedText.stdout.contains("now 0"), "stdout: \(removedText.stdout)")

        let assets = try run(["library", "album-assets", pkgURL.path, "Alb", "--json"])
        XCTAssertEqual(assets.status, 0, "stderr: \(assets.stderr)")
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(assets.stdout.utf8)) as? [Any],
            "stdout: \(assets.stdout)")
        XCTAssertTrue(rows.isEmpty, "stdout: \(assets.stdout)")
    }
}
