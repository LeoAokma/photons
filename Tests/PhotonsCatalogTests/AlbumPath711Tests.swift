import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 711 — `photonsctl library album-path <pkg> <album> [--json]` 输出父相册链（根→目标），
/// 通过真正运行 `.build/debug/photonsctl` 二进制验证。
final class AlbumPath711Tests: XCTestCase {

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
            .appendingPathComponent("photons-albpath-711-\(UUID().uuidString)", isDirectory: true)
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

    private func jsonRows(_ result: (status: Int32, stdout: String, stderr: String)) throws -> [[String: Any]] {
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let obj = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8))
        return try XCTUnwrap(obj as? [[String: Any]], "stdout: \(result.stdout)")
    }

    func testPathRootToLeaf() throws {
        let parentRow = try jsonObject(try run(["library", "album-create", pkgURL.path, "Parent", "--json"]))
        let parentId = try XCTUnwrap(parentRow["id"] as? String, "stdout: \(parentRow)")
        let childRow = try jsonObject(try run(["library", "album-create", pkgURL.path, "Child",
                                               "--parent", "Parent", "--json"]))
        let childId = try XCTUnwrap(childRow["id"] as? String, "stdout: \(childRow)")
        let grandchildRow = try jsonObject(try run(["library", "album-create", pkgURL.path, "Grandchild",
                                                    "--parent", "Child", "--json"]))
        let grandchildId = try XCTUnwrap(grandchildRow["id"] as? String, "stdout: \(grandchildRow)")

        let byName = try jsonRows(try run(["library", "album-path", pkgURL.path, "Grandchild", "--json"]))
        XCTAssertEqual(byName.compactMap { $0["name"] as? String }, ["Parent", "Child", "Grandchild"],
                       "stdout: \(byName)")
        XCTAssertEqual(byName.compactMap { $0["id"] as? String }, [parentId, childId, grandchildId],
                       "stdout: \(byName)")
        XCTAssertTrue(byName.allSatisfy { Set($0.keys) == ["id", "name"] }, "stdout: \(byName)")

        let byId = try jsonRows(try run(["library", "album-path", pkgURL.path, grandchildId, "--json"]))
        XCTAssertEqual(byId.compactMap { $0["name"] as? String }, ["Parent", "Child", "Grandchild"],
                       "stdout: \(byId)")
        XCTAssertEqual(byId.compactMap { $0["id"] as? String }, [parentId, childId, grandchildId],
                       "stdout: \(byId)")

        let rootOnly = try jsonRows(try run(["library", "album-path", pkgURL.path, "Parent", "--json"]))
        XCTAssertEqual(rootOnly.count, 1, "stdout: \(rootOnly)")
        XCTAssertEqual(rootOnly.first?["name"] as? String, "Parent")
        XCTAssertEqual(rootOnly.first?["id"] as? String, parentId)

        let text = try run(["library", "album-path", pkgURL.path, "Grandchild"])
        XCTAssertEqual(text.status, 0, "stderr: \(text.stderr)")
        XCTAssertTrue(text.stdout.contains("Parent / Child / Grandchild"), "stdout: \(text.stdout)")
    }

    func testUnknownAlbumDies() throws {
        let result = try run(["library", "album-path", pkgURL.path, "Nope"])
        XCTAssertNotEqual(result.status, 0)
        let combined = result.stderr + result.stdout
        XCTAssertTrue(combined.contains("Nope") || combined.contains("no album"),
                      "stderr: \(result.stderr) stdout: \(result.stdout)")
    }
}
