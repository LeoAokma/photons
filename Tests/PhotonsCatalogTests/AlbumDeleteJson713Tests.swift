import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 713 — `photonsctl library album-delete <pkg> <album> --json` 只输出单行 JSON，
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class AlbumDeleteJson713Tests: XCTestCase {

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
            .appendingPathComponent("photons-albdel-713-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("albums.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for (id, rel, hash) in [("a1", "a1.jpg", "hash-713-a1"),
                                    ("a2", "a2.jpg", "hash-713-a2")] {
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

    private func jsonArray(_ args: [String]) throws -> [Any] {
        let result = try run(args)
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [Any],
            "stdout: \(result.stdout)")
    }

    func testAlbumDeleteJsonSingleDocument() throws {
        let alb = try catalog.createAlbum(named: "Alb")
        _ = try catalog.addAssets(["a1"], toAlbum: alb.id)

        let result = try run(["library", "album-delete", pkgURL.path, "Alb", "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
            "stdout: \(result.stdout)")
        XCTAssertEqual(obj["albums"] as? Int, 1)
        XCTAssertEqual(obj["entries"] as? Int, 1)
        XCTAssertEqual(obj["photos"] as? Int, 2)

        let trimmedLines = result.stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline)
        XCTAssertEqual(trimmedLines.count, 1, "stdout: \(result.stdout)")

        let albums = try jsonArray(["library", "albums", pkgURL.path, "--json"])
        XCTAssertTrue(albums.isEmpty, "stdout albums: \(albums)")

        let assetsJSON = try jsonArray(["library", "assets", pkgURL.path, "--json"])
        let ids = assetsJSON.compactMap { ($0 as? [String: Any])?["id"] as? String }
        XCTAssertTrue(ids.contains("a1"), "ids: \(ids)")
        XCTAssertTrue(ids.contains("a2"), "ids: \(ids)")
    }

    func testTextModeUnchanged() throws {
        let alb2 = try catalog.createAlbum(named: "Alb2")
        _ = try catalog.addAssets(["a2"], toAlbum: alb2.id)

        let result = try run(["library", "album-delete", pkgURL.path, "Alb2"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        XCTAssertTrue(result.stdout.contains("deleted    albums 1  entries 1"),
                      "stdout: \(result.stdout)")

        let albums = try jsonArray(["library", "albums", pkgURL.path, "--json"])
        XCTAssertTrue(albums.isEmpty, "stdout albums: \(albums)")
    }
}
