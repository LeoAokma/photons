import XCTest
import Foundation

/// 739 — `photonsctl thumbs` 的缺参 die 文案与 `--help` usage 必须列出全部
/// `ThumbsTierArg` / `ThumbsStrategyArg` CaseIterable 取值，不再漂移；
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class ThumbsUsageSync739Tests: XCTestCase {

    private let expectedTierList = "grid|filmstrip|full|t256|t512|t1024|t2048|t4096"
    private let expectedStrategyList = "graph|preview|auto|filter|thumbnail"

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

    func testThumbsUsageListsAllEnums() throws {
        let result = try run(["thumbs"])
        let combined = result.stdout + result.stderr
        XCTAssertNotEqual(result.status, 0, "thumbs without args should fail")
        XCTAssertTrue(combined.contains(expectedTierList),
                      "missing full tier list: \(combined)")
        XCTAssertTrue(combined.contains(expectedStrategyList),
                      "missing full strategy list: \(combined)")
        XCTAssertFalse(combined.contains("grid|filmstrip|full]"),
                       "old truncated tier list still present: \(combined)")
        XCTAssertFalse(combined.contains("graph|preview|auto]"),
                       "old truncated strategy list still present: \(combined)")
    }

    func testHelpUsageListsAllEnums() throws {
        let result = try run(["--help"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        XCTAssertTrue(result.stdout.contains("t4096"), "stdout: \(result.stdout)")
        XCTAssertTrue(result.stdout.contains("thumbnail"), "stdout: \(result.stdout)")
        XCTAssertTrue(result.stdout.contains("--tier"), "stdout: \(result.stdout)")
        XCTAssertTrue(result.stdout.contains("--strategy"), "stdout: \(result.stdout)")
        XCTAssertTrue(result.stdout.contains(expectedTierList),
                      "missing full tier list: \(result.stdout)")
        XCTAssertTrue(result.stdout.contains(expectedStrategyList),
                      "missing full strategy list: \(result.stdout)")
        XCTAssertFalse(result.stdout.contains("grid|filmstrip|full]"),
                       "old truncated tier list still present: \(result.stdout)")
        XCTAssertFalse(result.stdout.contains("--strategy auto|filter|thumbnail]"),
                       "old truncated strategy list still present: \(result.stdout)")
    }
}
