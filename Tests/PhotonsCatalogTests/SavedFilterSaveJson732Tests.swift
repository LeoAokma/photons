import XCTest
import Foundation
@testable import PhotonsCatalog

/// 732 — `photonsctl library saved-filter-save --json` 输出追加 `name` / `sort`，
/// 与 `library saved-filters --json` 对齐。通过真正运行 `.build/debug/photonsctl` 验证。
final class SavedFilterSaveJson732Tests: XCTestCase {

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
            .appendingPathComponent("photons-saved-filter-732-\(UUID().uuidString)", isDirectory: true)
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

    func testSaveJsonCarriesNameAndSort() throws {
        let result = try run([
            "library", "saved-filter-save", pkgURL.path,
            " Night ", #"{"version":1,"slots":[]}"#, "--sort", "manual",
        ])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
            "stdout: \(result.stdout)")
        XCTAssertEqual(obj["saved"] as? Bool, true)
        let id = try XCTUnwrap(obj["id"] as? String)
        XCTAssertFalse(id.isEmpty)
        XCTAssertEqual(obj["name"] as? String, "Night")
        XCTAssertEqual(obj["sort"] as? String, "manual")

        let row = try XCTUnwrap(
            savedFilters().first { ($0["name"] as? String) == "Night" },
            "saved-filters missing Night")
        XCTAssertEqual(row["id"] as? String, id)
        XCTAssertEqual(row["sort"] as? String, "manual")
    }

    func testSaveWithoutSortYieldsEmpty() throws {
        let result = try run([
            "library", "saved-filter-save", pkgURL.path,
            "Day", "{}",
        ])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let lines = result.stdout.split(whereSeparator: \.isNewline)
        XCTAssertEqual(lines.count, 1, "stdout: \(result.stdout)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
            "stdout: \(result.stdout)")
        XCTAssertEqual(obj["saved"] as? Bool, true)
        let id = try XCTUnwrap(obj["id"] as? String)
        XCTAssertFalse(id.isEmpty)
        XCTAssertEqual(obj["name"] as? String, "Day")
        XCTAssertEqual(obj["sort"] as? String, "")

        let row = try XCTUnwrap(
            savedFilters().first { ($0["name"] as? String) == "Day" },
            "saved-filters missing Day")
        XCTAssertEqual(row["id"] as? String, id)
        let sortValue = row["sort"]
        XCTAssertTrue(sortValue == nil || sortValue is NSNull,
                      "expected null/missing sort, got \(String(describing: sortValue))")
    }
}
