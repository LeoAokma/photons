import XCTest
import Foundation
@testable import PhotonsCatalog

/// 673 — `photonsctl cache trim <pkg> [--json]` 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class CacheTrimCli673Tests: XCTestCase {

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
            .appendingPathComponent("photons-cache-trim-673-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("cache.\(LibraryLayout.packageExtension)")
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

    func testTrimJsonOnFreshLibrary() throws {
        let result = try run(["cache", "trim", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let data = Data(result.stdout.utf8)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "stdout: \(result.stdout)")
        for key in ["before", "after", "evicted", "freed_bytes",
                    "shadowed_previews", "stale_large", "lru", "temp_files"] {
            XCTAssertNotNil(object[key], "missing key \(key) in \(result.stdout)")
        }
        XCTAssertEqual(object["before"] as? Int, 0)
        XCTAssertEqual(object["after"] as? Int, 0)
        XCTAssertEqual(object["evicted"] as? Int, 0)
        XCTAssertEqual(object["freed_bytes"] as? Int, 0)
        XCTAssertEqual(object["temp_files"] as? Int, 0)
    }

    func testTrimRemovesOldTempFile() throws {
        let shard = layout.cacheDirectory
            .appendingPathComponent("thumbs", isDirectory: true)
            .appendingPathComponent("p", isDirectory: true)
            .appendingPathComponent("ab", isDirectory: true)
            .appendingPathComponent("cd", isDirectory: true)
        try FileManager.default.createDirectory(at: shard, withIntermediateDirectories: true)
        let tempFile = shard.appendingPathComponent(".abc.tmp-673")
        try Data("stale".utf8).write(to: tempFile)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)],
            ofItemAtPath: tempFile.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempFile.path))

        let result = try run(["cache", "trim", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
            "stdout: \(result.stdout)")
        let removed = try XCTUnwrap(object["temp_files"] as? Int, "stdout: \(result.stdout)")
        XCTAssertGreaterThanOrEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempFile.path))
    }

    func testTrimTextOutputAndErrors() throws {
        let text = try run(["cache", "trim", pkgURL.path])
        XCTAssertEqual(text.status, 0, "stderr: \(text.stderr)")
        for token in ["before", "after", "evicted", "temp_files"] {
            XCTAssertTrue(text.stdout.contains(token), "stdout: \(text.stdout)")
        }

        let badSub = try run(["cache", "nope", pkgURL.path])
        XCTAssertNotEqual(badSub.status, 0)
        XCTAssertTrue((badSub.stderr + badSub.stdout).contains("unknown cache subcommand"),
                      "stderr: \(badSub.stderr) stdout: \(badSub.stdout)")

        let missing = try run(["cache", "trim", "/nonexistent/pkg"])
        XCTAssertNotEqual(missing.status, 0)
    }

    /// 673 回归：不得顶掉既有线性缓存命令 `photonsctl cache [--dir …] [--evict --limit-gb …]`。
    func testOldLinearCacheCommandStillWorks() throws {
        let dir = workDir.appendingPathComponent("linear-cache", isDirectory: true)
        let plain = try run(["cache", "--dir", dir.path])
        XCTAssertEqual(plain.status, 0, "stderr: \(plain.stderr)")
        XCTAssertTrue(plain.stdout.contains("cache dir"), "stdout: \(plain.stdout)")
        XCTAssertTrue(plain.stdout.contains("total"), "stdout: \(plain.stdout)")
        let evict = try run(["cache", "--dir", dir.path, "--evict", "--limit-gb", "1"])
        XCTAssertEqual(evict.status, 0, "stderr: \(evict.stderr)")
        XCTAssertTrue(evict.stdout.contains("after evict"), "stdout: \(evict.stdout)")
    }

}
