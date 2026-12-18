import XCTest
import Foundation
@testable import PhotonsCatalog

/// 740 — `photonsctl library saved-filter-delete --json` 输出追加 `name`（按传入 positional 原样），
/// 既有 `deleted` 不变。通过真正运行 `.build/debug/photonsctl` 验证。
final class SavedFilterDeleteJson740Tests: XCTestCase {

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
            .appendingPathComponent("photons-saved-filter-740-\(UUID().uuidString)", isDirectory: true)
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

    func testDeleteJsonCarriesName() throws {
        let saved = try run([
            "library", "saved-filter-save", pkgURL.path,
            "Night", "{}", "--json",
        ])
        XCTAssertEqual(saved.status, 0, "stderr: \(saved.stderr)")

        let deleted = try run([
            "library", "saved-filter-delete", pkgURL.path,
            "Night", "--json",
        ])
        XCTAssertEqual(deleted.status, 0, "stderr: \(deleted.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(deleted.stdout.utf8)) as? [String: Any],
            "stdout: \(deleted.stdout)")
        XCTAssertEqual(obj["deleted"] as? Bool, true)
        XCTAssertEqual(obj["name"] as? String, "Night")

        let list = try run(["library", "saved-filters", pkgURL.path, "--json"])
        XCTAssertEqual(list.status, 0, "stderr: \(list.stderr)")
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(list.stdout.utf8)) as? [[String: Any]],
            "stdout: \(list.stdout)")
        XCTAssertEqual(rows.count, 0)
    }

    func testDeleteMissingYieldsFalseWithName() throws {
        let deleted = try run([
            "library", "saved-filter-delete", pkgURL.path,
            "Nope", "--json",
        ])
        XCTAssertEqual(deleted.status, 0, "stderr: \(deleted.stderr)")
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(deleted.stdout.utf8)) as? [String: Any],
            "stdout: \(deleted.stdout)")
        XCTAssertEqual(obj["deleted"] as? Bool, false)
        XCTAssertEqual(obj["name"] as? String, "Nope")
    }
}
