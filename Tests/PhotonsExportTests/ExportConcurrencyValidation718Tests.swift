import XCTest
import Foundation

/// 718 — `photonsctl export batch --concurrency` 严格校验：非法值在选片前立即失败，
/// 合法正整数沿用原 1...2 夹取逻辑；通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class ExportConcurrencyValidation718Tests: XCTestCase {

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
            .appendingPathComponent("photons-export-concurrency-718-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("concurrency.photonslibrary")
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

    func testBadConcurrencyDiesBeforeSelection() throws {
        for bad in ["abc", "0", "-1"] {
            let result = try runBatch(["--concurrency", bad])
            let output = result.stderr + result.stdout
            XCTAssertNotEqual(result.status, 0, "--concurrency \(bad) should fail")
            XCTAssertTrue(output.contains("--concurrency expects a positive integer"),
                          "--concurrency \(bad) output: \(output)")
            XCTAssertFalse(output.contains("no assets matched"),
                           "--concurrency \(bad) should fail before selection; output: \(output)")
        }
    }

    func testValidConcurrencyReachesSelection() throws {
        for good in ["1", "2", "3"] {
            let result = try runBatch(["--concurrency", good])
            let output = result.stderr + result.stdout
            XCTAssertNotEqual(result.status, 0, "--concurrency \(good) empty catalog should fail selection")
            XCTAssertTrue(output.contains("no assets matched"),
                          "--concurrency \(good) output: \(output)")
        }
    }
}
