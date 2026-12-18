import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 689 — `photonsctl library assets --json` 追加 filename/ext/flag/colorLabel/width/height 字段。
final class CatalogCliAssetsFields689Tests: XCTestCase {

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
            .appendingPathComponent("photons-fields-689-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("fields.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, width, height, rating, flag, color_label,
                                   develop_json, develop_version, render_version, imported_at, deleted)
                VALUES('a', 'r1', 'a.jpg', 'a.jpg', 'jpg', 'jpeg', 10, 0, 'hash-a',
                       4000, 3000, 4, 'pick', 'red', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                """)
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, width, height, rating, flag, color_label,
                                   develop_json, develop_version, render_version, imported_at, deleted)
                VALUES('b', 'r1', 'b.dng', 'b.dng', 'dng', 'raw', 10, 0, 'hash-b',
                       6000, 4000, 0, NULL, NULL, '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                """)
        }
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
                      file: StaticString = #filePath, line: UInt = #line) throws -> [String: [String: Any]] {
        let result = try run(flags)
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)", file: file, line: line)
        let data = Data(result.stdout.utf8)
        let parsed = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            "stdout: \(result.stdout)", file: file, line: line)
        var byPath: [String: [String: Any]] = [:]
        for row in parsed {
            if let relPath = row["relPath"] as? String {
                byPath[relPath] = row
            }
        }
        return byPath
    }

    func testAssetsJsonCarriesNewFields() throws {
        let byPath = try rows([])
        XCTAssertEqual(Set(byPath.keys), ["a.jpg", "b.dng"])

        let a = try XCTUnwrap(byPath["a.jpg"], "missing a.jpg")
        XCTAssertEqual(a["filename"] as? String, "a.jpg")
        XCTAssertEqual(a["ext"] as? String, "jpg")
        XCTAssertEqual(a["flag"] as? String, "pick")
        XCTAssertEqual(a["colorLabel"] as? String, "red")
        XCTAssertEqual(a["width"] as? Int, 4000)
        XCTAssertEqual(a["height"] as? Int, 3000)
        XCTAssertEqual(a["rating"] as? Int, 4)
        XCTAssertEqual(a["kind"] as? String, "jpeg")

        let b = try XCTUnwrap(byPath["b.dng"], "missing b.dng")
        XCTAssertEqual(b["filename"] as? String, "b.dng")
        XCTAssertEqual(b["ext"] as? String, "dng")
        XCTAssertEqual(b["flag"] as? String, "")
        XCTAssertEqual(b["colorLabel"] as? String, "")
        XCTAssertEqual(b["width"] as? Int, 6000)
        XCTAssertEqual(b["height"] as? Int, 4000)
        XCTAssertEqual(b["kind"] as? String, "raw")
    }

    func testFilteredJsonAlsoCarriesNewFields() throws {
        let picked = try rows(["--flag", "pick"])
        XCTAssertEqual(Set(picked.keys), ["a.jpg"])
        XCTAssertEqual(picked["a.jpg"]?["width"] as? Int, 4000)

        let raw = try rows(["--kind", "raw"])
        XCTAssertEqual(Set(raw.keys), ["b.dng"])
        XCTAssertEqual(raw["b.dng"]?["flag"] as? String, "")
    }
}
