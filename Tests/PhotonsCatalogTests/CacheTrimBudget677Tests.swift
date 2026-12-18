import XCTest
import Foundation
@testable import PhotonsCatalog

/// 677 — `photonsctl cache trim <pkg> --budget-mb N --max-files N` 策略覆盖的 Process 集成测试。
final class CacheTrimBudget677Tests: XCTestCase {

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
            .appendingPathComponent("photons-cache-trim-677-\(UUID().uuidString)", isDirectory: true)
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

    private func parseJSON(_ stdout: String) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        return try XCTUnwrap(object, "stdout: \(stdout)")
    }

    @discardableResult
    private func makeOldJPEGs(count: Int) throws -> URL {
        let shard = layout.cacheDirectory
            .appendingPathComponent("thumbs", isDirectory: true)
            .appendingPathComponent("p", isDirectory: true)
            .appendingPathComponent("ab", isDirectory: true)
            .appendingPathComponent("cd", isDirectory: true)
        try FileManager.default.createDirectory(at: shard, withIntermediateDirectories: true)
        let payload = Data(repeating: 0xAB, count: 100_000)
        for i in 1...count {
            let file = shard.appendingPathComponent("fake\(i).jpg")
            try payload.write(to: file)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -3600)],
                ofItemAtPath: file.path)
        }
        return shard
    }

    private func remainingJPEGCount() -> Int {
        let thumbs = layout.cacheDirectory.appendingPathComponent("thumbs", isDirectory: true)
        guard let en = FileManager.default.enumerator(at: thumbs, includingPropertiesForKeys: nil) else {
            return 0
        }
        var count = 0
        for case let u as URL in en where u.pathExtension.lowercased() == "jpg" {
            count += 1
        }
        return count
    }

    func testBudgetOverrideEvictsOldPayloads() throws {
        try makeOldJPEGs(count: 4)
        XCTAssertEqual(remainingJPEGCount(), 4)

        let args = ["cache", "trim", pkgURL.path, "--budget-mb", "0.0001", "--json"]
        let first = try run(args)
        XCTAssertEqual(first.status, 0, "stderr: \(first.stderr)")
        let obj = try parseJSON(first.stdout)
        let before = try XCTUnwrap(obj["before"] as? Int, "stdout: \(first.stdout)")
        let after = try XCTUnwrap(obj["after"] as? Int, "stdout: \(first.stdout)")
        let evicted = try XCTUnwrap(obj["evicted"] as? Int, "stdout: \(first.stdout)")
        let freed = try XCTUnwrap(obj["freed_bytes"] as? Int, "stdout: \(first.stdout)")
        XCTAssertGreaterThanOrEqual(before, 400_000)
        XCTAssertGreaterThan(evicted, 0)
        XCTAssertGreaterThan(freed, 0)
        XCTAssertLessThanOrEqual(after, 100)
        XCTAssertLessThanOrEqual(after, before)
        XCTAssertEqual(remainingJPEGCount(), 0)

        let second = try run(args)
        XCTAssertEqual(second.status, 0, "stderr: \(second.stderr)")
        let obj2 = try parseJSON(second.stdout)
        let before2 = try XCTUnwrap(obj2["before"] as? Int, "stdout: \(second.stdout)")
        let after2 = try XCTUnwrap(obj2["after"] as? Int, "stdout: \(second.stdout)")
        XCTAssertEqual(before2, after)
        XCTAssertEqual(before2, after2)
    }

    func testMaxFilesOverrideEvictsToLimit() throws {
        try makeOldJPEGs(count: 4)
        XCTAssertEqual(remainingJPEGCount(), 4)

        let result = try run(["cache", "trim", pkgURL.path,
                              "--max-files", "1", "--budget-mb", "1000", "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let obj = try parseJSON(result.stdout)
        let evicted = try XCTUnwrap(obj["evicted"] as? Int, "stdout: \(result.stdout)")
        XCTAssertGreaterThanOrEqual(evicted, 3)
        XCTAssertLessThanOrEqual(remainingJPEGCount(), 1)
    }

    func testDefaultsUnchangedAndBadValues() throws {
        let defaults = try run(["cache", "trim", pkgURL.path, "--json"])
        XCTAssertEqual(defaults.status, 0, "stderr: \(defaults.stderr)")
        let obj = try parseJSON(defaults.stdout)
        XCTAssertEqual(obj["before"] as? Int, 0)
        XCTAssertEqual(obj["evicted"] as? Int, 0)

        for bad in ["-1", "abc"] {
            let result = try run(["cache", "trim", pkgURL.path, "--budget-mb", bad, "--json"])
            XCTAssertNotEqual(result.status, 0, "args: --budget-mb \(bad)")
            XCTAssertTrue((result.stderr + result.stdout)
                .contains("--budget-mb expects a non-negative number"),
                          "stderr: \(result.stderr) stdout: \(result.stdout)")
        }

        let badMax = try run(["cache", "trim", pkgURL.path, "--max-files", "-2", "--json"])
        XCTAssertNotEqual(badMax.status, 0)
        XCTAssertTrue((badMax.stderr + badMax.stdout)
            .contains("--max-files expects a non-negative integer"),
                      "stderr: \(badMax.stderr) stdout: \(badMax.stdout)")

        // 673 回归：旧线性缓存命令仍可用。
        let linearDir = workDir.appendingPathComponent("linear", isDirectory: true)
        let linear = try run(["cache", "--dir", linearDir.path])
        XCTAssertEqual(linear.status, 0, "stderr: \(linear.stderr)")
        XCTAssertTrue(linear.stdout.contains("cache dir"), "stdout: \(linear.stdout)")
    }
}
