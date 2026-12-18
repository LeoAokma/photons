import XCTest
import Foundation

/// 700 — `photonsctl cache --evict --limit-gb N` 严格校验与默认值的 Process 集成测试。
final class CacheEvictLimit700Tests: XCTestCase {

    private var workDir: URL!
    private var linearDir: URL!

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
            .appendingPathComponent("photons-cache-evict-700-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        linearDir = workDir.appendingPathComponent("linear", isDirectory: true)
        try FileManager.default.createDirectory(at: linearDir, withIntermediateDirectories: true)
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

    func testBadLimitGbDies() throws {
        for bad in ["abc", "-1", "nan", "inf"] {
            let result = try run(["cache", "--dir", linearDir.path,
                                  "--evict", "--limit-gb", bad])
            XCTAssertNotEqual(result.status, 0, "args: --limit-gb \(bad)")
            XCTAssertTrue((result.stderr + result.stdout)
                .contains("--limit-gb expects a non-negative number"),
                          "args: --limit-gb \(bad) stderr: \(result.stderr) stdout: \(result.stdout)")
        }
    }

    func testValidLimitGbAndDefault() throws {
        let zero = try run(["cache", "--dir", linearDir.path, "--evict", "--limit-gb", "0"])
        XCTAssertEqual(zero.status, 0, "stderr: \(zero.stderr)")
        XCTAssertTrue(zero.stdout.contains("after evict"), "stdout: \(zero.stdout)")

        let fraction = try run(["cache", "--dir", linearDir.path, "--evict", "--limit-gb", "1.5"])
        XCTAssertEqual(fraction.status, 0, "stderr: \(fraction.stderr)")
        XCTAssertTrue(fraction.stdout.contains("after evict"), "stdout: \(fraction.stdout)")

        let defaulted = try run(["cache", "--dir", linearDir.path, "--evict"])
        XCTAssertEqual(defaulted.status, 0, "stderr: \(defaulted.stderr)")
        XCTAssertTrue(defaulted.stdout.contains("limit 20 GB"), "stdout: \(defaulted.stdout)")

        // --limit-gb without --evict is not validated and ignored as before.
        let ignored = try run(["cache", "--dir", linearDir.path, "--limit-gb", "-1"])
        XCTAssertEqual(ignored.status, 0, "stderr: \(ignored.stderr)")
        XCTAssertFalse(ignored.stdout.contains("after evict"), "stdout: \(ignored.stdout)")
        let lines = ignored.stdout.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2, "stdout: \(ignored.stdout)")
        XCTAssertTrue(lines[0].hasPrefix("cache dir"), "stdout: \(ignored.stdout)")
        XCTAssertTrue(lines[1].hasPrefix("total"), "stdout: \(ignored.stdout)")
    }
}
