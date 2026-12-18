import XCTest
import Foundation

/// 701 — `photonsctl export batch` 的 `--rating` / `--limit` 解析失败不再静默忽略，
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class ExportBatchArgsStrict701Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!
    private var outDir: URL!
    private var presetURL: URL!

    private var photonsctlURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()        // Tests/PhotonsExportTests
            .deletingLastPathComponent()        // Tests
            .deletingLastPathComponent()        // worktree
            .appendingPathComponent(".build/debug/photonsctl")
    }

    override func setUpWithError() throws {
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")

        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-export-args-701-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("args.photonslibrary")
        outDir = workDir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        presetURL = workDir.appendingPathComponent("preset.json")
        try Data(#"{"format":"jpeg"}"#.utf8).write(to: presetURL)

        let created = try run(["library", "create", pkgURL.path])
        XCTAssertEqual(created.status, 0,
                       "stdout: \(created.stdout) stderr: \(created.stderr)")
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

    private func runBatch(_ extra: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        try run(["export", "batch", pkgURL.path,
                 "--out", outDir.path,
                 "--preset", presetURL.path] + extra)
    }

    func testBadRatingAndLimitDie() throws {
        for bad in ["abc", "6", "-1"] {
            let result = try runBatch(["--rating", bad])
            let output = result.stderr + result.stdout
            XCTAssertNotEqual(result.status, 0, "--rating \(bad) should fail")
            XCTAssertTrue(output.contains("--rating expects an integer 0...5"),
                          "--rating \(bad) output: \(output)")
            XCTAssertFalse(output.contains("no assets matched"),
                           "--rating \(bad) should fail before selection; output: \(output)")
        }

        for bad in ["abc", "0", "-5"] {
            let result = try runBatch(["--limit", bad])
            let output = result.stderr + result.stdout
            XCTAssertNotEqual(result.status, 0, "--limit \(bad) should fail")
            XCTAssertTrue(output.contains("--limit expects a positive integer"),
                          "--limit \(bad) output: \(output)")
            XCTAssertFalse(output.contains("no assets matched"),
                           "--limit \(bad) should fail before selection; output: \(output)")
        }
    }

    func testValidValuesProceedToSelection() throws {
        let rated = try runBatch(["--rating", "3", "--limit", "5"])
        XCTAssertNotEqual(rated.status, 0)
        XCTAssertTrue((rated.stderr + rated.stdout).contains("no assets matched"),
                      "stdout: \(rated.stdout) stderr: \(rated.stderr)")

        let zero = try runBatch(["--rating", "0", "--limit", "1"])
        XCTAssertNotEqual(zero.status, 0)
        XCTAssertTrue((zero.stderr + zero.stdout).contains("no assets matched"),
                      "stdout: \(zero.stdout) stderr: \(zero.stderr)")
    }
}
