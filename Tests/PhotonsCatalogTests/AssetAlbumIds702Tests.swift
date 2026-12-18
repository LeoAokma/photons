import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 702 — `library asset --json` 与 `library assets --json` 每行携带 `albumIds`。
final class AssetAlbumIds702Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!
    private var catalog: Catalog!
    private var albumBetaID: String!
    private var albumAlphaID: String!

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
            .appendingPathComponent("photons-albumids-702-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("albumids.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for (id, rating) in [("k1", 5), ("k2", 3)] {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, width, height, rating, flag, color_label,
                                       develop_json, develop_version, render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 12345, 1700000000,
                           ?, 4000, 3000, ?, 'pick', 'red', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-\(id)", rating])
            }
        }

        let beta = try catalog.createAlbum(named: "Beta")
        let alpha = try catalog.createAlbum(named: "Alpha")
        albumBetaID = beta.id
        albumAlphaID = alpha.id
        _ = try catalog.addAssets(["k1"], toAlbum: beta.id)
        _ = try catalog.addAssets(["k1"], toAlbum: alpha.id)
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

    private var expectedAlbumIDs: Set<String> {
        Set([albumAlphaID, albumBetaID])
    }

    func testAssetJsonCarriesAlbumIds() throws {
        let k1Result = try run(["library", "asset", pkgURL.path, "k1", "--json"])
        XCTAssertEqual(k1Result.status, 0, "stderr: \(k1Result.stderr)")
        let k1 = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(k1Result.stdout.utf8)) as? [String: Any],
            "stdout: \(k1Result.stdout)")

        XCTAssertEqual(k1["id"] as? String, "k1")
        XCTAssertEqual(k1["relPath"] as? String, "k1.jpg")
        XCTAssertEqual(k1["filename"] as? String, "k1.jpg")
        XCTAssertEqual(k1["ext"] as? String, "jpg")
        XCTAssertEqual(k1["kind"] as? String, "jpeg")
        XCTAssertEqual(k1["rating"] as? Int, 5)
        XCTAssertEqual(k1["flag"] as? String, "pick")
        XCTAssertEqual(k1["colorLabel"] as? String, "red")
        XCTAssertEqual(k1["width"] as? Int, 4000)
        XCTAssertEqual(k1["height"] as? Int, 3000)
        XCTAssertEqual(k1["contentHash"] as? String, "hash-k1")
        XCTAssertEqual(k1["size"] as? Int, 12345)
        XCTAssertEqual(k1["keywords"] as? [String], [])

        let k1AlbumIds = try XCTUnwrap(k1["albumIds"] as? [String])
        XCTAssertEqual(k1AlbumIds.count, 2)
        XCTAssertEqual(Set(k1AlbumIds), expectedAlbumIDs)

        let k2Result = try run(["library", "asset", pkgURL.path, "k2", "--json"])
        XCTAssertEqual(k2Result.status, 0, "stderr: \(k2Result.stderr)")
        let k2 = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(k2Result.stdout.utf8)) as? [String: Any],
            "stdout: \(k2Result.stdout)")
        XCTAssertEqual(k2["id"] as? String, "k2")
        XCTAssertEqual(k2["albumIds"] as? [String], [])
    }

    func testAssetsJsonCarriesAlbumIds() throws {
        let result = try run(["library", "assets", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]],
            "stdout: \(result.stdout)")
        XCTAssertEqual(rows.count, 2)

        var map: [String: [String: Any]] = [:]
        for row in rows {
            if let id = row["id"] as? String { map[id] = row }
        }
        XCTAssertEqual(Set(map.keys), ["k1", "k2"])

        let k1 = try XCTUnwrap(map["k1"])
        XCTAssertEqual(k1["relPath"] as? String, "k1.jpg")
        XCTAssertEqual(k1["filename"] as? String, "k1.jpg")
        XCTAssertEqual(k1["ext"] as? String, "jpg")
        XCTAssertEqual(k1["kind"] as? String, "jpeg")
        XCTAssertEqual(k1["rating"] as? Int, 5)
        XCTAssertEqual(k1["flag"] as? String, "pick")
        XCTAssertEqual(k1["colorLabel"] as? String, "red")
        XCTAssertEqual(k1["width"] as? Int, 4000)
        XCTAssertEqual(k1["height"] as? Int, 3000)
        XCTAssertEqual(k1["keywords"] as? [String], [])

        let k1AlbumIds = try XCTUnwrap(k1["albumIds"] as? [String])
        XCTAssertEqual(k1AlbumIds.count, 2)
        XCTAssertEqual(Set(k1AlbumIds), expectedAlbumIDs)

        let k2 = try XCTUnwrap(map["k2"])
        XCTAssertEqual(k2["relPath"] as? String, "k2.jpg")
        XCTAssertEqual(k2["rating"] as? Int, 3)
        XCTAssertEqual(k2["keywords"] as? [String], [])
        XCTAssertEqual(k2["albumIds"] as? [String], [])
    }
}
