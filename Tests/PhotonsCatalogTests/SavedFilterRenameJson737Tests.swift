import XCTest
import Foundation
@testable import PhotonsCatalog

/// 737 — `photonsctl library saved-filter-rename --json` 输出追加 `oldName` / `newName`
///（按传入 positional 原样），既有 `renamed` 不变。通过真正运行 `.build/debug/photonsctl` 验证。
final class SavedFilterRenameJson737Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!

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
            .appendingPathComponent("photons-saved-filter-737-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("saved-filter.\(LibraryLayout.packageExtension)")
        _ = try Catalog.create(at: pkgURL)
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

    private func savedFilters(_ file: StaticString = #filePath, line: UInt = #line) throws -> [[String: Any]] {
        let result = try run(["library", "saved-filters", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)", file: file, line: line)
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]],
            "stdout: \(result.stdout)", file: file, line: line)
    }

    func testRenameJsonCarriesOldNew() throws {
        let saved = try run([
            "library", "saved-filter-save", pkgURL.path,
            "Old", #"{"version":1,"slots":[]}"#, "--json",
        ])
        XCTAssertEqual(saved.status, 0, "stderr: \(saved.stderr)")
        let savedObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(saved.stdout.utf8)) as? [String: Any],
            "stdout: \(saved.stdout)")
        let id = try XCTUnwrap(savedObj["id"] as? String)
        XCTAssertFalse(id.isEmpty)

        let renamed = try run([
            "library", "saved-filter-rename", pkgURL.path,
            "Old", "New", "--json",
        ])
        XCTAssertEqual(renamed.status, 0, "stderr: \(renamed.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(renamed.stdout.utf8)) as? [String: Any],
            "stdout: \(renamed.stdout)")
        XCTAssertEqual(obj["renamed"] as? Bool, true)
        XCTAssertEqual(obj["oldName"] as? String, "Old")
        XCTAssertEqual(obj["newName"] as? String, "New")

        let rows = try savedFilters()
        let row = try XCTUnwrap(
            rows.first { ($0["name"] as? String) == "New" },
            "saved-filters missing New")
        XCTAssertEqual(row["id"] as? String, id)
    }

    func testRenameMissingYieldsFalseWithNames() throws {
        let renamed = try run([
            "library", "saved-filter-rename", pkgURL.path,
            "Nope", "Whatever", "--json",
        ])
        XCTAssertEqual(renamed.status, 0, "stderr: \(renamed.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(renamed.stdout.utf8)) as? [String: Any],
            "stdout: \(renamed.stdout)")
        XCTAssertEqual(obj["renamed"] as? Bool, false)
        XCTAssertEqual(obj["oldName"] as? String, "Nope")
        XCTAssertEqual(obj["newName"] as? String, "Whatever")
    }
}
