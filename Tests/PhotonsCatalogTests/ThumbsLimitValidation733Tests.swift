import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 733 — `photonsctl thumbs --limit` 必须为正整数，否则 die；
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class ThumbsLimitValidation733Tests: XCTestCase {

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
            .appendingPathComponent("photons-thumbs-733-\(UUID().uuidString)", isDirectory: true)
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

    func testBadLimitDiesBeforeSelection() throws {
        for bad in ["abc", "0", "-5"] {
            let result = try runThumbs(["--limit", bad])
            let combined = result.stderr + result.stdout
            XCTAssertNotEqual(result.status, 0, "--limit \(bad) should fail")
            XCTAssertTrue(combined.contains("--limit expects a positive integer"),
                          "--limit \(bad) stderr: \(result.stderr) stdout: \(result.stdout)")
            XCTAssertFalse(combined.contains("no assets matched"),
                           "--limit \(bad) failed before selection: \(combined)")
        }
    }

    func testValidLimitReachesSelection() throws {
        for args in [["--limit", "1"], ["--limit", "25"], []] {
            let result = try runThumbs(args)
            let combined = result.stderr + result.stdout
            XCTAssertNotEqual(result.status, 0, "empty catalog should fail for args \(args)")
            XCTAssertTrue(combined.contains("no assets matched"),
                          "args \(args) stderr: \(result.stderr) stdout: \(result.stdout)")
        }
    }
}
