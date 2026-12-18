import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 709 — `photonsctl library album-create <pkg> <name> --parent <album> [--json]`
/// 支持子相册，`--json` 输出带 `parentId`；通过真正运行 `.build/debug/photonsctl` 验证。
final class AlbumParentCreate709Tests: XCTestCase {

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
            .appendingPathComponent("photons-albparent-709-\(UUID().uuidString)", isDirectory: true)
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

    private func jsonObject(_ result: (status: Int32, stdout: String, stderr: String)) throws -> [String: Any] {
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let obj = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8))
        return try XCTUnwrap(obj as? [String: Any], "stdout: \(result.stdout)")
    }

    func testCreateChildByParentNameAndId() throws {
        let parentResult = try run(["library", "album-create", pkgURL.path, "Parent", "--json"])
        let parentRow = try jsonObject(parentResult)
        let parentId = try XCTUnwrap(parentRow["id"] as? String, "stdout: \(parentResult.stdout)")
        XCTAssertEqual(parentRow["name"] as? String, "Parent")
        XCTAssertEqual(parentRow["count"] as? Int, 0)
        XCTAssertEqual(parentRow["parentId"] as? String, "",
                       "stdout: \(parentResult.stdout)")

        let childResult = try run(["library", "album-create", pkgURL.path, "Child",
                                   "--parent", "Parent", "--json"])
        let childRow = try jsonObject(childResult)
        XCTAssertEqual(childRow["name"] as? String, "Child")
        XCTAssertEqual(childRow["parentId"] as? String, parentId,
                       "stdout: \(childResult.stdout)")
        XCTAssertNotEqual(childRow["id"] as? String, parentId)

        let grandchildResult = try run(["library", "album-create", pkgURL.path, "Grandchild",
                                        "--parent", parentId, "--json"])
        let grandchildRow = try jsonObject(grandchildResult)
        XCTAssertEqual(grandchildRow["name"] as? String, "Grandchild")
        XCTAssertEqual(grandchildRow["parentId"] as? String, parentId,
                       "stdout: \(grandchildResult.stdout)")

        let albumsResult = try run(["library", "albums", pkgURL.path, "--json"])
        XCTAssertEqual(albumsResult.status, 0, "stderr: \(albumsResult.stderr)")
        let rawRows = try JSONSerialization.jsonObject(with: Data(albumsResult.stdout.utf8))
        let rows = try XCTUnwrap(rawRows as? [[String: Any]], "stdout: \(albumsResult.stdout)")
        XCTAssertEqual(rows.count, 3, "stdout: \(albumsResult.stdout)")

        let byName = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (String, [String: Any])? in
            guard let name = row["name"] as? String else { return nil }
            return (name, row)
        })
        let parent = try XCTUnwrap(byName["Parent"], "stdout: \(albumsResult.stdout)")
        XCTAssertEqual(parent["parentId"] as? String, "")
        XCTAssertEqual(parent["id"] as? String, parentId)
        XCTAssertEqual(parent["count"] as? Int, 0)
        XCTAssertNotNil(parent["sort"] as? Int)
        XCTAssertFalse((parent["createdAt"] as? String ?? "").isEmpty)

        let child = try XCTUnwrap(byName["Child"], "stdout: \(albumsResult.stdout)")
        XCTAssertEqual(child["parentId"] as? String, parentId)
        XCTAssertEqual(child["count"] as? Int, 0)
        XCTAssertNotNil(child["sort"] as? Int)
        XCTAssertFalse((child["createdAt"] as? String ?? "").isEmpty)

        let grandchild = try XCTUnwrap(byName["Grandchild"], "stdout: \(albumsResult.stdout)")
        XCTAssertEqual(grandchild["parentId"] as? String, parentId)
        XCTAssertEqual(grandchild["count"] as? Int, 0)
        XCTAssertNotNil(grandchild["sort"] as? Int)
        XCTAssertFalse((grandchild["createdAt"] as? String ?? "").isEmpty)
    }

    func testUnknownParentDies() throws {
        for name in ["Parent", "Child", "Grandchild"] {
            _ = try catalog.createAlbum(named: name)
        }

        let result = try run(["library", "album-create", pkgURL.path, "Orphan",
                              "--parent", "Nope", "--json"])
        XCTAssertNotEqual(result.status, 0)
        let combined = result.stderr + result.stdout
        XCTAssertTrue(combined.contains("Nope") || combined.contains("no album"),
                      "stderr: \(result.stderr) stdout: \(result.stdout)")

        let albumsResult = try run(["library", "albums", pkgURL.path, "--json"])
        XCTAssertEqual(albumsResult.status, 0, "stderr: \(albumsResult.stderr)")
        let rawRows = try JSONSerialization.jsonObject(with: Data(albumsResult.stdout.utf8))
        let rows = try XCTUnwrap(rawRows as? [[String: Any]], "stdout: \(albumsResult.stdout)")
        let names = rows.compactMap { $0["name"] as? String }.sorted()
        XCTAssertEqual(names, ["Child", "Grandchild", "Parent"],
                       "stdout: \(albumsResult.stdout)")
    }
}
