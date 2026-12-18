import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 688 — `AssetFilter.kindEquals` 与 `photonsctl library assets --kind` 的过滤行为。
final class CatalogCliKind688Tests: XCTestCase {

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
            .appendingPathComponent("photons-kind-688-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("kind.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        let rows: [(id: String, relPath: String, ext: String, kind: String, rating: Int)] = [
            ("a", "a.dng", "dng", "raw", 5),
            ("b", "b.jpg", "jpg", "jpeg", 0),
            ("c", "c.jpg", "jpg", "jpeg", 0),
            ("d", "d.heic", "heic", "heic", 4),
        ]
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for row in rows {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, rating, develop_json,
                                       develop_version, render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, ?, ?, 10, 0, ?, ?, '{}', 1, 1,
                           '2026-01-01T00:00:00Z', 0)
                    """, arguments: [row.id, row.relPath, row.relPath, row.ext, row.kind,
                                     "hash-\(row.id)", row.rating])
            }
        }
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private func relPaths(_ filter: AssetFilter) throws -> Set<String> {
        Set(try catalog.assets(filter).map(\.relPath))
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

    private func cliRelPaths(_ flags: [String],
                             file: StaticString = #filePath, line: UInt = #line) throws -> Set<String> {
        let result = try run(flags)
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)", file: file, line: line)
        let data = Data(result.stdout.utf8)
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            "stdout: \(result.stdout)", file: file, line: line)
        return Set(rows.compactMap { $0["relPath"] as? String })
    }

    func testCatalogKindFilter() throws {
        var f = AssetFilter()
        f.kindEquals = "raw"
        XCTAssertEqual(try relPaths(f), ["a.dng"])

        f.kindEquals = "jpeg"
        XCTAssertEqual(try relPaths(f), ["b.jpg", "c.jpg"])

        f.kindEquals = "heic"
        XCTAssertEqual(try relPaths(f), ["d.heic"])

        f.kindEquals = "RAW "
        XCTAssertEqual(try relPaths(f), ["a.dng"])

        f.kindEquals = nil
        XCTAssertEqual(try relPaths(f), ["a.dng", "b.jpg", "c.jpg", "d.heic"])
        f.kindEquals = ""
        XCTAssertEqual(try relPaths(f), ["a.dng", "b.jpg", "c.jpg", "d.heic"])
        f.kindEquals = "   "
        XCTAssertEqual(try relPaths(f), ["a.dng", "b.jpg", "c.jpg", "d.heic"])

        f.kindEquals = "jpeg"
        f.filenameContains = "b"
        XCTAssertEqual(try relPaths(f), ["b.jpg"])
    }

    func testCliKindFlag() throws {
        XCTAssertEqual(try cliRelPaths(["--kind", "raw"]), ["a.dng"])
        XCTAssertEqual(try cliRelPaths(["--kind", "jpeg"]), ["b.jpg", "c.jpg"])
        XCTAssertEqual(try cliRelPaths(["--kind", "heic"]), ["d.heic"])

        // a rating 5, d rating 4.
        XCTAssertEqual(try cliRelPaths(["--kind", "raw", "--rating", "5"]), ["a.dng"])
        XCTAssertEqual(try cliRelPaths(["--kind", "heic", "--rating", "5"]), [])
        XCTAssertEqual(try cliRelPaths(["--kind", "heic", "--rating", "4"]), ["d.heic"])

        let bad = try run(["--kind", "gif"])
        XCTAssertNotEqual(bad.status, 0)
        XCTAssertTrue((bad.stderr + bad.stdout).contains("--kind must be raw, jpeg or heic"),
                      "stderr: \(bad.stderr) stdout: \(bad.stdout)")
    }
}
