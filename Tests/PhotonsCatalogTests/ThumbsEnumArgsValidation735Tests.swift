import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 735 — `photonsctl thumbs --tier` / `--strategy` 非法值必须 die 并列出全部合法值，不再静默回落；
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class ThumbsEnumArgsValidation735Tests: XCTestCase {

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
            .appendingPathComponent("photons-thumbs-735-\(UUID().uuidString)", isDirectory: true)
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

    func testBadTierAndStrategyDieBeforeSelection() throws {
        let badTier = try runThumbs(["--tier", "bogus"])
        let tierCombined = badTier.stderr + badTier.stdout
        XCTAssertNotEqual(badTier.status, 0, "--tier bogus should fail")
        XCTAssertTrue(tierCombined.contains("--tier must be one of"),
                      "--tier bogus stderr: \(badTier.stderr) stdout: \(badTier.stdout)")
        for raw in ["grid", "filmstrip", "full", "t256", "t512", "t1024", "t2048", "t4096"] {
            XCTAssertTrue(tierCombined.contains(raw),
                          "--tier error should list \(raw): \(tierCombined)")
        }
        XCTAssertFalse(tierCombined.contains("no assets matched"),
                       "--tier bogus should fail before selection: \(tierCombined)")

        let badStrategy = try runThumbs(["--strategy", "bogus"])
        let strategyCombined = badStrategy.stderr + badStrategy.stdout
        XCTAssertNotEqual(badStrategy.status, 0, "--strategy bogus should fail")
        XCTAssertTrue(strategyCombined.contains("--strategy must be one of"),
                      "--strategy bogus stderr: \(badStrategy.stderr) stdout: \(badStrategy.stdout)")
        for raw in ["graph", "preview", "auto", "filter", "thumbnail"] {
            XCTAssertTrue(strategyCombined.contains(raw),
                          "--strategy error should list \(raw): \(strategyCombined)")
        }
        XCTAssertFalse(strategyCombined.contains("no assets matched"),
                       "--strategy bogus should fail before selection: \(strategyCombined)")
    }

    func testValidEnumsReachSelection() throws {
        let cases: [[String]] = [
            ["--tier", "t2048", "--strategy", "auto"],
            ["--tier", "grid", "--strategy", "preview"],
            [],
        ]
        for args in cases {
            let result = try runThumbs(args)
            let combined = result.stderr + result.stdout
            XCTAssertNotEqual(result.status, 0, "empty catalog should fail for args \(args)")
            XCTAssertTrue(combined.contains("no assets matched"),
                          "args \(args) stderr: \(result.stderr) stdout: \(result.stdout)")
        }
    }
}
