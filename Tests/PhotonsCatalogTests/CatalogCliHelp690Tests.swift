import XCTest
import Foundation

/// 690 — `photonsctl help` / `--help` / `-h` / 无参统一打印 usage 并 exit 0，
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class CatalogCliHelp690Tests: XCTestCase {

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

    func testHelpTokensExitZeroWithUsage() throws {
        let invocations: [[String]] = [["--help"], ["-h"], ["help"], []]
        var stdouts: [String] = []
        for args in invocations {
            let result = try run(args)
            XCTAssertEqual(result.status, 0, "args: \(args), stderr: \(result.stderr)")
            XCTAssertTrue(result.stdout.contains("photonsctl — Photons acceptance harness"),
                          "args: \(args), stdout: \(result.stdout)")
            XCTAssertTrue(result.stdout.contains("photonsctl cache sweep <pkg> [--json]"),
                          "args: \(args), stdout: \(result.stdout)")
            XCTAssertTrue(result.stdout.contains("photonsctl library asset"),
                          "args: \(args), stdout: \(result.stdout)")
            stdouts.append(result.stdout)
        }
        let first = try XCTUnwrap(stdouts.first)
        for (i, out) in stdouts.enumerated().dropFirst() {
            XCTAssertEqual(out, first, "args: \(invocations[i]) stdout differs from --help")
        }
    }

    func testUnknownCommandStillFails() throws {
        let result = try run(["bogus"])
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue((result.stderr + result.stdout).contains("unknown command 'bogus'"),
                      "stderr: \(result.stderr) stdout: \(result.stdout)")
    }
}
