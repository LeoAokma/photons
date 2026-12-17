import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 669 — 文件名大小写不敏感子串搜索：`AssetFilter.filenameContains` → `instr(lower(a.filename), lower(?))`。
final class CatalogSearch669Tests: XCTestCase {

    private var workDir: URL!
    private var catalog: Catalog!

    private let sunset001 = "a-sunset-001"
    private let night = "a-night"
    private let sunset002 = "a-sunset-002"
    private let percent = "a-percent"

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-search-669-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let pkg = workDir.appendingPathComponent("search.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkg)
        let rows: [(id: String, filename: String, ext: String, kind: String, rating: Int)] = [
            (sunset001, "Sunset_001.dng", "dng", "raw", 3),
            (night, "night.jpg", "jpg", "jpeg", 1),
            (sunset002, "SUNSET_002.DNG", "DNG", "raw", 5),
            (percent, "a%b_c.jpg", "jpg", "jpeg", 2),
        ]
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for row in rows {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, rating, develop_json, develop_version,
                                       render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, ?, ?, 10, 0, ?, ?, '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [row.id, row.filename, row.filename, row.ext, row.kind,
                                     "hash-\(row.id)", row.rating])
            }
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func files(_ filter: AssetFilter) throws -> [String] {
        try catalog.assets(filter).map(\.filename)
    }

    func testCaseInsensitiveSubstringMatchesFilename() throws {
        XCTAssertEqual(Set(try files(AssetFilter(filenameContains: "sunset"))),
                       ["Sunset_001.dng", "SUNSET_002.DNG"])
        XCTAssertEqual(try files(AssetFilter(filenameContains: "001")), ["Sunset_001.dng"])
        XCTAssertEqual(try files(AssetFilter(filenameContains: "NIGHT")), ["night.jpg"])
        XCTAssertEqual(Set(try files(AssetFilter(filenameContains: "jpg"))),
                       ["night.jpg", "a%b_c.jpg"])
        XCTAssertEqual(try files(AssetFilter(filenameContains: "zzz")), [])
        XCTAssertEqual(try catalog.assets(AssetFilter(filenameContains: nil)).count, 4)
        XCTAssertEqual(try catalog.assets(AssetFilter(filenameContains: "")).count, 4)
        XCTAssertEqual(try catalog.assets(AssetFilter(filenameContains: "   ")).count, 4)
    }

    func testWildcardCharactersAreLiteral() throws {
        XCTAssertEqual(try files(AssetFilter(filenameContains: "%")), ["a%b_c.jpg"])
        XCTAssertEqual(Set(try files(AssetFilter(filenameContains: "_"))),
                       ["Sunset_001.dng", "SUNSET_002.DNG", "a%b_c.jpg"])
    }

    func testCombinesWithRatingAndAlbumOrCriteria() throws {
        XCTAssertEqual(try files(AssetFilter(ratingAtLeast: 4, filenameContains: "sunset")),
                       ["SUNSET_002.DNG"])
        XCTAssertEqual(Set(try files(AssetFilter(ratingAtLeast: 1, filenameContains: "sunset"))),
                       ["Sunset_001.dng", "SUNSET_002.DNG"])
        XCTAssertEqual(try catalog.assets(AssetFilter(
            ratingAtLeast: 1, limit: 1, filenameContains: "sunset")).count, 1)
    }
}
