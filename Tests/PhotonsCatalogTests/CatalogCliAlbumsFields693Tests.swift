import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 693 — `photonsctl library albums <pkg> --json` 补齐 `parentId` / `createdAt` 字段，
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class CatalogCliAlbumsFields693Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!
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
            .appendingPathComponent("photons-albums-693-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("albums.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)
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

    func testAlbumsJsonCarriesParentAndCreatedAt() throws {
        let parent = try catalog.createAlbum(named: "Parent")
        _ = try catalog.createAlbum(named: "Child", parentId: parent.id)
        let expected = try catalog.albums()
        let expectedParent = try XCTUnwrap(expected.first { $0.name == "Parent" })
        let expectedChild = try XCTUnwrap(expected.first { $0.name == "Child" })

        let result = try run(["library", "albums", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let data = Data(result.stdout.utf8)
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            "stdout: \(result.stdout)")
        let byName = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (String, [String: Any])? in
            guard let name = row["name"] as? String else { return nil }
            return (name, row)
        })

        let parentRow = try XCTUnwrap(byName["Parent"], "stdout: \(result.stdout)")
        XCTAssertEqual(parentRow["parentId"] as? String, "")
        let parentCreated = try XCTUnwrap(parentRow["createdAt"] as? String)
        XCTAssertFalse(parentCreated.isEmpty)
        XCTAssertEqual(parentCreated, expectedParent.createdAt)
        XCTAssertEqual(parentRow["id"] as? String, expectedParent.id)
        XCTAssertEqual(parentRow["name"] as? String, "Parent")
        XCTAssertEqual(parentRow["count"] as? Int, expectedParent.count)
        XCTAssertEqual(parentRow["sort"] as? Int, expectedParent.sort)

        let childRow = try XCTUnwrap(byName["Child"], "stdout: \(result.stdout)")
        XCTAssertEqual(childRow["parentId"] as? String, parent.id)
        let childCreated = try XCTUnwrap(childRow["createdAt"] as? String)
        XCTAssertFalse(childCreated.isEmpty)
        XCTAssertEqual(childCreated, expectedChild.createdAt)
        XCTAssertEqual(childRow["id"] as? String, expectedChild.id)
        XCTAssertEqual(childRow["name"] as? String, "Child")
        XCTAssertEqual(childRow["count"] as? Int, expectedChild.count)
        XCTAssertEqual(childRow["sort"] as? Int, expectedChild.sort)
    }

    func testEmptyLibrary() throws {
        let result = try run(["library", "albums", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let data = Data(result.stdout.utf8)
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [Any],
            "stdout: \(result.stdout)")
        XCTAssertTrue(rows.isEmpty, "stdout: \(result.stdout)")
    }
}
