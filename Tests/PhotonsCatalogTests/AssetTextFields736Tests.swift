import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 736 — `library asset <pkg> <id>` 文本输出补齐 keywords / albumIds / missing / deleted。
final class AssetTextFields736Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!
    private var catalog: Catalog!
    private var albumID: String!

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
            .appendingPathComponent("photons-asset-text-736-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("assettext.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for id in ["t1", "t2"] {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, width, height, capture_time, capture_local_date,
                                       rating, flag, color_label, develop_json, develop_version,
                                       render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 12345, 1700000000,
                           ?, 4000, 3000, '2026-01-02T03:04:05Z', '2026-01-02',
                           4, 'pick', 'red', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-\(id)"])
            }
        }

        XCTAssertEqual(try catalog.addKeywords(["Travel", "food"], toAssets: ["t1"]), 2)
        let album = try catalog.createAlbum(named: "Alb")
        albumID = album.id
        _ = try catalog.addAssets(["t1"], toAlbum: album.id)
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

    func testTextShowsKeywordsAlbumsAndStatus() throws {
        let t1 = try run(["library", "asset", pkgURL.path, "t1"])
        XCTAssertEqual(t1.status, 0, "stderr: \(t1.stderr)")
        XCTAssertTrue(t1.stdout.contains("keywords  food,Travel"), "stdout: \(t1.stdout)")
        XCTAssertTrue(t1.stdout.contains("albumIds  \(albumID!)"), "stdout: \(t1.stdout)")
        XCTAssertTrue(t1.stdout.contains("missing  false"), "stdout: \(t1.stdout)")
        XCTAssertTrue(t1.stdout.contains("deleted  false"), "stdout: \(t1.stdout)")
        // 既有行仍在
        XCTAssertTrue(t1.stdout.contains("id  t1"), "stdout: \(t1.stdout)")
        XCTAssertTrue(t1.stdout.contains("relPath  t1.jpg"), "stdout: \(t1.stdout)")
        XCTAssertTrue(t1.stdout.contains("filename  t1.jpg"), "stdout: \(t1.stdout)")
        XCTAssertTrue(t1.stdout.contains("contentHash  hash-t1"), "stdout: \(t1.stdout)")
        XCTAssertTrue(t1.stdout.contains("mtime  "), "stdout: \(t1.stdout)")
        XCTAssertTrue(t1.stdout.contains("size  12345"), "stdout: \(t1.stdout)")

        let t2 = try run(["library", "asset", pkgURL.path, "t2"])
        XCTAssertEqual(t2.status, 0, "stderr: \(t2.stderr)")
        XCTAssertTrue(t2.stdout.contains("keywords  \n"), "stdout: \(t2.stdout)")
        XCTAssertTrue(t2.stdout.contains("albumIds  \n"), "stdout: \(t2.stdout)")
        XCTAssertTrue(t2.stdout.contains("missing  false"), "stdout: \(t2.stdout)")
        XCTAssertTrue(t2.stdout.contains("deleted  false"), "stdout: \(t2.stdout)")

        let deleted = try run(["library", "asset-delete", pkgURL.path, "t2"])
        XCTAssertEqual(deleted.status, 0, "stderr: \(deleted.stderr)")

        let t2AfterDelete = try run(["library", "asset", pkgURL.path, "t2"])
        XCTAssertEqual(t2AfterDelete.status, 0, "stderr: \(t2AfterDelete.stderr)")
        XCTAssertTrue(t2AfterDelete.stdout.contains("deleted  true"), "stdout: \(t2AfterDelete.stdout)")
        XCTAssertTrue(t2AfterDelete.stdout.contains("missing  false"), "stdout: \(t2AfterDelete.stdout)")
    }

    func testJsonBranchUnchanged() throws {
        let result = try run(["library", "asset", pkgURL.path, "t1", "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
            "stdout: \(result.stdout)")

        XCTAssertEqual(obj["id"] as? String, "t1")
        XCTAssertEqual(obj["relPath"] as? String, "t1.jpg")
        XCTAssertEqual(obj["filename"] as? String, "t1.jpg")
        XCTAssertEqual(obj["ext"] as? String, "jpg")
        XCTAssertEqual(obj["kind"] as? String, "jpeg")
        XCTAssertEqual(obj["rating"] as? Int, 4)
        XCTAssertEqual(obj["contentHash"] as? String, "hash-t1")
        XCTAssertEqual(obj["size"] as? Int, 12345)
        XCTAssertEqual(obj["keywords"] as? [String], ["food", "Travel"])
        XCTAssertEqual(obj["albumIds"] as? [String], [albumID])
        XCTAssertEqual(obj["missing"] as? Bool, false)
        XCTAssertEqual(obj["deleted"] as? Bool, false)
    }
}
