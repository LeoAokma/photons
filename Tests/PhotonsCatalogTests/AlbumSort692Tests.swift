import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 692 — `Catalog.setAlbumSort(id:sort:)` 与 `photonsctl library album-sort <pkg> <album> <sort>`。
final class AlbumSort692Tests: XCTestCase {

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
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-albumsort-692-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("sort.\(LibraryLayout.packageExtension)")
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

    func testSetAlbumSortReordersAlbums() throws {
        let catalog = try Catalog.create(at: pkgURL)
        let a = try catalog.createAlbum(named: "A")
        let b = try catalog.createAlbum(named: "B")
        let c = try catalog.createAlbum(named: "C")
        XCTAssertEqual([a.sort, b.sort, c.sort], [0, 1, 2])
        XCTAssertEqual(try catalog.albums().map(\.name), ["A", "B", "C"])

        let moved = try catalog.setAlbumSort(id: b.id, sort: -1)
        XCTAssertTrue(moved)
        let afterMove = try catalog.albums()
        XCTAssertEqual(afterMove.map(\.name), ["B", "A", "C"])
        XCTAssertEqual(afterMove.first { $0.id == b.id }?.sort, -1)

        // Tie on sort=0 between A and C: name COLLATE NOCASE decides (A before C), B stays first.
        XCTAssertTrue(try catalog.setAlbumSort(id: c.id, sort: 0))
        XCTAssertTrue(try catalog.setAlbumSort(id: a.id, sort: 0))
        let tied = try catalog.albums()
        XCTAssertEqual(tied.map(\.name), ["B", "A", "C"])
        XCTAssertEqual(tied.first { $0.id == a.id }?.sort, 0)
        XCTAssertEqual(tied.first { $0.id == c.id }?.sort, 0)

        XCTAssertFalse(try catalog.setAlbumSort(id: "nope", sort: 1))
    }

    func testCliAlbumSortAndErrors() throws {
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")

        let catalog = try Catalog.create(at: pkgURL)
        _ = try catalog.createAlbum(named: "First")
        _ = try catalog.createAlbum(named: "Second")

        func albumNames(_ result: (status: Int32, stdout: String, stderr: String)) throws -> [String] {
            XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
            let obj = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8))
            let rows = try XCTUnwrap(obj as? [[String: Any]], "stdout: \(result.stdout)")
            return rows.compactMap { $0["name"] as? String }
        }

        let initial = try run(["library", "albums", pkgURL.path, "--json"])
        XCTAssertEqual(try albumNames(initial), ["First", "Second"])

        let sorted = try run(["library", "album-sort", pkgURL.path, "Second", "-5"])
        XCTAssertEqual(sorted.status, 0, "stderr: \(sorted.stderr)")
        XCTAssertTrue(sorted.stdout.contains("\"sorted\":true"), "stdout: \(sorted.stdout)")

        let reordered = try run(["library", "albums", pkgURL.path, "--json"])
        XCTAssertEqual(try albumNames(reordered), ["Second", "First"])

        let badInt = try run(["library", "album-sort", pkgURL.path, "Second", "x"])
        XCTAssertNotEqual(badInt.status, 0)
        XCTAssertTrue((badInt.stderr + badInt.stdout).contains("album-sort needs an integer sort"),
                      "stderr: \(badInt.stderr) stdout: \(badInt.stdout)")

        let missing = try run(["library", "album-sort", pkgURL.path])
        XCTAssertNotEqual(missing.status, 0)
        XCTAssertTrue((missing.stderr + missing.stdout).contains("library album-sort <pkg> <album> <sort>"),
                      "stderr: \(missing.stderr) stdout: \(missing.stdout)")
    }
}
