import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 734 — `photonsctl thumbs --visible/--concurrency` 必须为正整数，否则 die；
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class ThumbsIntArgsValidation734Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!
    private var outDir: URL!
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
            .appendingPathComponent("photons-thumbs-734-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("thumbs.\(LibraryLayout.packageExtension)")
        outDir = workDir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        catalog = try Catalog.create(at: pkgURL)
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private func runThumbs(_ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = photonsctlURL
        process.arguments = ["thumbs", pkgURL.path, "--out", outDir.path] + args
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

    func testBadVisibleAndConcurrencyDieBeforeSelection() throws {
        for bad in ["abc", "0", "-2"] {
            let result = try runThumbs(["--visible", bad])
            let combined = result.stderr + result.stdout
            XCTAssertNotEqual(result.status, 0, "--visible \(bad) should fail")
            XCTAssertTrue(combined.contains("--visible expects a positive integer"),
                          "--visible \(bad) stderr: \(result.stderr) stdout: \(result.stdout)")
            XCTAssertFalse(combined.contains("no assets matched"),
                           "--visible \(bad) failed before selection: \(combined)")
        }
        for bad in ["abc", "0", "-1"] {
            let result = try runThumbs(["--concurrency", bad])
            let combined = result.stderr + result.stdout
            XCTAssertNotEqual(result.status, 0, "--concurrency \(bad) should fail")
            XCTAssertTrue(combined.contains("--concurrency expects a positive integer"),
                          "--concurrency \(bad) stderr: \(result.stderr) stdout: \(result.stdout)")
            XCTAssertFalse(combined.contains("no assets matched"),
                           "--concurrency \(bad) failed before selection: \(combined)")
        }
    }

    func testValidValuesReachSelection() throws {
        for args in [["--visible", "1", "--concurrency", "1"],
                     ["--visible", "25", "--concurrency", "16"],
                     []] {
            let result = try runThumbs(args)
            let combined = result.stderr + result.stdout
            XCTAssertNotEqual(result.status, 0, "empty catalog should fail for args \(args)")
            XCTAssertTrue(combined.contains("no assets matched"),
                          "args \(args) stderr: \(result.stderr) stdout: \(result.stdout)")
        }
    }
}
