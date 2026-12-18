import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 680 — `photonsctl cache sweep <pkg> [--json]` through the real `.build/debug/photonsctl` binary.
final class CacheSweepCli680Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!
    private var layout: LibraryLayout!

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
            .appendingPathComponent("photons-cache-sweep-680-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("sweep.\(LibraryLayout.packageExtension)")
        let catalog = try Catalog.create(at: pkgURL)
        layout = catalog.layout
    }

    override func tearDownWithError() throws {
        if let layout { try? FileManager.default.removeItem(at: layout.cacheDirectory) }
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

    private func insertAsset(_ catalog: Catalog, id: String, hash: String) throws {
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, develop_json, develop_version,
                                   render_version, imported_at, deleted)
                VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 10, 0, ?, '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                """, arguments: [id, "\(id).jpg", "a.jpg", hash])
        }
    }

    func testSweepRemovesOrphanAndKeepsReachableHD() throws {
        let catalog = try Catalog.open(at: pkgURL)
        try insertAsset(catalog, id: "a1", hash: "hash-a")
        let doc = try catalog.develop(forAsset: "a1")
        let key = ThumbKey.hdJPEG(contentHash: "hash-a", document: doc)

        // Open the cache once so the hd layout stamp exists before the CLI opens it; otherwise its
        // first-open layout migration would delete the whole hd tree (including the orphan) itself.
        let cache = try ThumbnailCache(layout: layout)
        let fm = FileManager.default
        let keyURL = cache.url(for: key)
        try fm.createDirectory(at: keyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("reachable-thumb".utf8).write(to: keyURL)

        let orphan = layout.cacheDirectory
            .appendingPathComponent("thumbs", isDirectory: true)
            .appendingPathComponent("hd", isDirectory: true)
            .appendingPathComponent("orphan-680.jpg")
        try fm.createDirectory(at: orphan.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("orphan-thumb".utf8).write(to: orphan)
        XCTAssertTrue(fm.fileExists(atPath: keyURL.path))
        XCTAssertTrue(fm.fileExists(atPath: orphan.path))

        let result = try run(["cache", "sweep", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
            "stdout: \(result.stdout)")
        let removed = try XCTUnwrap(object["removed"] as? Int, "stdout: \(result.stdout)")
        let keys = try XCTUnwrap(object["keys"] as? Int, "stdout: \(result.stdout)")
        XCTAssertGreaterThanOrEqual(removed, 1, "stdout: \(result.stdout)")
        XCTAssertGreaterThanOrEqual(keys, 1, "stdout: \(result.stdout)")
        XCTAssertTrue(fm.fileExists(atPath: keyURL.path), "reachable HD thumbnail must survive")
        XCTAssertFalse(fm.fileExists(atPath: orphan.path), "orphan HD thumbnail must be removed")
    }

    func testSweepEmptyLibrary() throws {
        let json = try run(["cache", "sweep", pkgURL.path, "--json"])
        XCTAssertEqual(json.status, 0, "stderr: \(json.stderr)")
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(json.stdout.utf8)) as? [String: Any],
            "stdout: \(json.stdout)")
        XCTAssertEqual(object["removed"] as? Int, 0, "stdout: \(json.stdout)")
        XCTAssertEqual(object["keys"] as? Int, 0, "stdout: \(json.stdout)")

        let text = try run(["cache", "sweep", pkgURL.path])
        XCTAssertEqual(text.status, 0, "stderr: \(text.stderr)")
        XCTAssertTrue(text.stdout.contains("removed 0"), "stdout: \(text.stdout)")
    }

    func testSweepErrorsAndLegacyCacheStillWorks() throws {
        let missingPkg = try run(["cache", "sweep"])
        XCTAssertNotEqual(missingPkg.status, 0)
        XCTAssertTrue((missingPkg.stderr + missingPkg.stdout).contains("cache sweep <pkg>"),
                      "stderr: \(missingPkg.stderr) stdout: \(missingPkg.stdout)")

        let nonexistent = try run(["cache", "sweep", "/nonexistent/pkg"])
        XCTAssertNotEqual(nonexistent.status, 0)

        let linearDir = workDir.appendingPathComponent("linear", isDirectory: true)
        let legacy = try run(["cache", "--dir", linearDir.path])
        XCTAssertEqual(legacy.status, 0, "stderr: \(legacy.stderr)")
        XCTAssertTrue(legacy.stdout.contains("cache dir"), "stdout: \(legacy.stdout)")
    }
}
