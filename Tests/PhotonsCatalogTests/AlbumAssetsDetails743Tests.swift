import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 743 — `photonsctl library album-assets <pkg> <album> --details --json` 返回成员资产摘要对象数组；
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class AlbumAssetsDetails743Tests: XCTestCase {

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
            .appendingPathComponent("photons-album-details-743-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("details.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for (id, rel, hash) in [("m1", "m1.jpg", "hash-743-m1"),
                                    ("m2", "m2.jpg", "hash-743-m2")] {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, width, height, capture_time, capture_local_date,
                                       rating, flag, color_label, develop_json, develop_version,
                                       render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 12345, 1700000000,
                           ?, 4000, 3000, '2026-01-02T03:04:05Z', '2026-01-02',
                           0, NULL, NULL, '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [id, rel, rel, hash])
            }
        }
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private func makeAlbumFixture() throws -> Album {
        let album = try catalog.createAlbum(named: "Alb")
        XCTAssertEqual(try catalog.addAssets(["m1", "m2"], toAlbum: album.id), 2)
        XCTAssertEqual(try catalog.addKeywords(["Food"], toAssets: ["m1"]), 1)
        try catalog.dbQueue.write { db in
            try db.execute(sql: "UPDATE assets SET rating = 4, width = 6000, height = 4000 WHERE id = 'm1'")
        }
        return album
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

    func testDetailsJsonReturnsAssets() throws {
        let album = try makeAlbumFixture()
        let expectedOrder = try catalog.albumAssetIDs(album.id)
        XCTAssertEqual(expectedOrder.count, 2)

        let result = try run(["library", "album-assets", pkgURL.path, "Alb", "--details", "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]],
            "stdout: \(result.stdout)")
        XCTAssertEqual(rows.count, 2, "stdout: \(result.stdout)")
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, expectedOrder)

        let requiredKeys: Set<String> = [
            "id", "relPath", "filename", "rating", "flag", "colorLabel",
            "width", "height", "missing", "deleted", "keywords",
        ]
        for row in rows {
            XCTAssertTrue(requiredKeys.isSubset(of: Set(row.keys)),
                          "missing keys in \(row)")
        }

        let byID = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (String, [String: Any])? in
            guard let id = row["id"] as? String else { return nil }
            return (id, row)
        })
        let m1 = try XCTUnwrap(byID["m1"], "stdout: \(result.stdout)")
        XCTAssertEqual(m1["relPath"] as? String, "m1.jpg")
        XCTAssertEqual(m1["filename"] as? String, "m1.jpg")
        XCTAssertEqual(m1["rating"] as? Int, 4)
        XCTAssertEqual(m1["flag"] as? String, "")
        XCTAssertEqual(m1["colorLabel"] as? String, "")
        XCTAssertEqual(m1["width"] as? Int, 6000)
        XCTAssertEqual(m1["height"] as? Int, 4000)
        XCTAssertEqual(m1["missing"] as? Bool, false)
        XCTAssertEqual(m1["deleted"] as? Bool, false)
        XCTAssertEqual(m1["keywords"] as? [String], ["Food"])

        let m2 = try XCTUnwrap(byID["m2"], "stdout: \(result.stdout)")
        XCTAssertEqual(m2["relPath"] as? String, "m2.jpg")
        XCTAssertEqual(m2["filename"] as? String, "m2.jpg")
        XCTAssertEqual(m2["keywords"] as? [String], [])
        for key in requiredKeys where key != "keywords" {
            XCTAssertNotNil(m2[key], "m2 missing \(key)")
        }
    }

    func testDefaultModesUnchanged() throws {
        let album = try makeAlbumFixture()
        let expectedOrder = try catalog.albumAssetIDs(album.id)
        XCTAssertEqual(expectedOrder.count, 2)

        let json = try run(["library", "album-assets", pkgURL.path, "Alb", "--json"])
        XCTAssertEqual(json.status, 0, "stderr: \(json.stderr)")
        let ids = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(json.stdout.utf8)) as? [String],
            "stdout: \(json.stdout)")
        XCTAssertEqual(ids, expectedOrder)

        let text = try run(["library", "album-assets", pkgURL.path, "Alb"])
        XCTAssertEqual(text.status, 0, "stderr: \(text.stderr)")
        XCTAssertTrue(text.stdout.contains("member     m1"), "stdout: \(text.stdout)")
        XCTAssertTrue(text.stdout.contains("album      Alb  2 photos"), "stdout: \(text.stdout)")
    }
}
