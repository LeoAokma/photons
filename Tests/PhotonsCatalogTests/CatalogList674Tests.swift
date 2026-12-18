import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 674 — `library assets` 分页（`AssetFilter.offset` + CLI `--offset`）与展示层排序（`--sort name|rating|date`）。
final class CatalogList674Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!
    private var catalog: Catalog!

    private struct Fixture {
        let id: String
        let filename: String
        let rating: Int
        let captureTime: String
    }

    private let fixtures: [Fixture] = [
        Fixture(id: "a", filename: "mango.jpg", rating: 1, captureTime: "2026-01-01T00:00:00Z"),
        Fixture(id: "b", filename: "Alpha.jpg", rating: 2, captureTime: "2026-01-02T00:00:00Z"),
        Fixture(id: "c", filename: "zeta.jpg", rating: 3, captureTime: "2026-01-03T00:00:00Z"),
        Fixture(id: "d", filename: "Beta.jpg", rating: 4, captureTime: "2026-01-04T00:00:00Z"),
        Fixture(id: "e", filename: "kiwi.jpg", rating: 5, captureTime: "2026-01-05T00:00:00Z"),
    ]

    private var photonsctlURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()        // Tests/PhotonsCatalogTests
            .deletingLastPathComponent()        // Tests
            .deletingLastPathComponent()        // worktree
            .appendingPathComponent(".build/debug/photonsctl")
    }

    override func setUpWithError() throws {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: photonsctlURL.path),
                      "expected built binary at \(photonsctlURL.path)")

        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-list-674-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("list.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for row in fixtures {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, rating, capture_time, develop_json, develop_version,
                                       render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 10, 0, ?, ?, ?, '{}', 1, 1,
                           '2026-01-01T00:00:00Z', 0)
                    """, arguments: [row.id, row.filename, row.filename, "hash-\(row.id)",
                                     row.rating, row.captureTime])
            }
        }
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    // MARK: - helpers

    private func run(_ flags: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = photonsctlURL
        process.arguments = ["library", "assets", pkgURL.path, "--json"] + flags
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

    private func relPaths(_ flags: [String],
                          file: StaticString = #filePath, line: UInt = #line) throws -> [String] {
        let result = try run(flags)
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)", file: file, line: line)
        let data = Data(result.stdout.utf8)
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            "stdout: \(result.stdout)", file: file, line: line)
        return rows.compactMap { $0["relPath"] as? String }
    }

    private func nameSorted(_ items: [Fixture]) -> [Fixture] {
        items.sorted { lhs, rhs in
            let c = lhs.filename.localizedStandardCompare(rhs.filename)
            if c != .orderedSame { return c == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    // MARK: - sorting

    func testSortNameRatingDateAndDefault() throws {
        let byName = nameSorted(fixtures).map(\.filename)
        XCTAssertEqual(try relPaths(["--sort", "name"]), byName)

        let byRating = fixtures.sorted { $0.rating > $1.rating }.map(\.filename)
        XCTAssertEqual(try relPaths(["--sort", "rating"]), byRating)

        let byDate = fixtures.sorted { $0.captureTime > $1.captureTime }.map(\.filename)
        XCTAssertEqual(try relPaths(["--sort", "date"]), byDate)

        // No ties in capture_time: SQL default (capture_time DESC, id) equals --sort date.
        let defaultOrder = try relPaths([])
        XCTAssertEqual(defaultOrder, byDate)
        XCTAssertEqual(try relPaths(["--sort", "date"]), defaultOrder)
    }

    // MARK: - pagination

    func testCatalogOffsetPagination() throws {
        let all = try catalog.assets(AssetFilter()).map(\.relPath)
        XCTAssertEqual(all.count, 5)

        let thirdAndFourth = Array(all[2..<4])
        XCTAssertEqual(try catalog.assets(AssetFilter(limit: 2, offset: 2)).map(\.relPath),
                       thirdAndFourth)
        XCTAssertEqual(try catalog.assets(AssetFilter(limit: 2, offset: 99)).map(\.relPath), [])
        XCTAssertEqual(try catalog.assets(AssetFilter(limit: 200, offset: -5)).map(\.relPath), all)
    }

    func testCliOffsetPagination() throws {
        let all = try relPaths([])
        let page = try relPaths(["--limit", "2", "--offset", "2"])
        XCTAssertEqual(page, Array(all[2..<4]))
        XCTAssertEqual(page.count, 2)
        XCTAssertEqual(try relPaths(["--offset", "99"]), [])
    }

    // MARK: - invalid input

    func testInvalidOffsetAndSortFail() throws {
        let badOffset = try run(["--offset", "-1"])
        XCTAssertNotEqual(badOffset.status, 0)
        XCTAssertTrue((badOffset.stderr + badOffset.stdout)
            .contains("--offset expects a non-negative integer"),
            "stderr: \(badOffset.stderr) stdout: \(badOffset.stdout)")

        let badSort = try run(["--sort", "foo"])
        XCTAssertNotEqual(badSort.status, 0)
        XCTAssertTrue((badSort.stderr + badSort.stdout)
            .contains("--sort must be name, rating or date"),
            "stderr: \(badSort.stderr) stdout: \(badSort.stdout)")
    }
}
