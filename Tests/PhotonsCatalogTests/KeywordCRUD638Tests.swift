import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 638 — 关键词可写可用：`Catalog` 写 API + `.keyword` 过滤维度 / facet 值。
final class KeywordCRUD638Tests: XCTestCase {

    private var workDir: URL!
    private var catalog: Catalog!
    private var a1 = "a1"
    private var a2 = "a2"
    private var a3 = "a3"

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-keyword-638-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let pkg = workDir.appendingPathComponent("keywords.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkg)
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for id in [a1, a2, a3] {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 10, 0, ?, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-\(id)"])
            }
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func countMap() throws -> [String: Int] {
        Dictionary(uniqueKeysWithValues: try catalog.keywordCounts().map { ($0.name, $0.assetCount) })
    }

    func testAddKeywordsCreatesRowsDedupesAndIsIdempotent() throws {
        XCTAssertEqual(try catalog.addKeywords(["旅行", " 夜景 ", "旅行", "   "],
                                               toAssets: [a1, a2]), 4)
        XCTAssertEqual(Set(try catalog.keywords(assetId: a1)), Set(["旅行", "夜景"]))

        let first = try catalog.keywordCounts()
        let second = try catalog.keywordCounts()
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.map(\.assetCount), [2, 2])
        XCTAssertEqual(first.map(\.name), ["夜景", "旅行"])
        XCTAssertEqual(first, [KeywordCount(name: "夜景", assetCount: 2),
                               KeywordCount(name: "旅行", assetCount: 2)])

        XCTAssertEqual(try catalog.addKeywords(["旅行", " 夜景 ", "旅行", "   "],
                                               toAssets: [a1, a2]), 0)
        XCTAssertEqual(try catalog.addKeywords(["旅行"], toAssets: ["ghost"]), 0)
    }

    func testRemoveAndSetKeywords() throws {
        XCTAssertEqual(try catalog.addKeywords(["旅行", "夜景"], toAssets: [a1, a2]), 4)

        XCTAssertEqual(try catalog.removeKeywords(["旅行"], fromAssets: [a1]), 1)
        XCTAssertEqual(try countMap(), ["夜景": 2, "旅行": 1])

        XCTAssertEqual(try catalog.setKeywords(["美食", "夜景"], forAsset: a1), 2)
        XCTAssertEqual(Set(try catalog.keywords(assetId: a1)), Set(["美食", "夜景"]))
        XCTAssertEqual(try catalog.setKeywords(["美食", "夜景", "美食"], forAsset: a1), 2)
        XCTAssertEqual(try catalog.removeKeywords(["不存在"], fromAssets: [a1]), 0)
        XCTAssertEqual(try catalog.setKeywords(["x"], forAsset: "ghost"), 0)

        try catalog.setDeleted(true, forAsset: a2)
        let counts = try catalog.keywordCounts()
        XCTAssertFalse(counts.contains { $0.assetCount == 0 })
        XCTAssertEqual(try countMap(), ["夜景": 1, "美食": 1])
    }

    func testKeywordFilterDimensionAndFacets() throws {
        XCTAssertTrue(FilterDimension.allCases.contains(.keyword))
        XCTAssertEqual(FilterDimension.keyword.rawValue, "keyword")
        XCTAssertFalse(FilterDimension.keyword.needsMetadata)

        XCTAssertEqual(try catalog.addKeywords(["旅行"], toAssets: [a2]), 1)
        XCTAssertEqual(try catalog.addKeywords(["美食"], toAssets: [a1]), 1)
        try catalog.setRating(5, forAsset: a1)
        try catalog.setRating(3, forAsset: a2)

        let travel = try catalog.assets(AssetFilter(
            limit: 200_000,
            criteria: [FilterCriterion(dimension: .keyword, value: "旅行")]))
        XCTAssertEqual(Set(travel.map(\.id)), [a2])

        let either = try catalog.assets(AssetFilter(
            limit: 200_000,
            criteria: [FilterCriterion(dimension: .keyword, value: "旅行"),
                       FilterCriterion(dimension: .keyword, value: "美食")]))
        XCTAssertEqual(Set(either.map(\.id)), [a1, a2])

        let travelAndFiveStars = try catalog.assets(AssetFilter(
            limit: 200_000,
            criteria: [FilterCriterion(dimension: .keyword, value: "旅行"),
                       FilterCriterion(dimension: .rating, value: "5")]))
        XCTAssertTrue(travelAndFiveStars.isEmpty)

        let facets = catalog.facetValues(.keyword)
        XCTAssertEqual(Set(facets), Set(["旅行", "美食"]))
        XCTAssertEqual(facets, catalog.facetValues(.keyword), "facet order must be stable")
        let expectedOrder = ["旅行", "美食"].sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        XCTAssertEqual(facets, expectedOrder)

        let fiveStarsOnly = AssetFilter(
            limit: 200_000,
            criteria: [FilterCriterion(dimension: .rating, value: "5")])
        XCTAssertEqual(catalog.facetValues(.keyword, filter: fiveStarsOnly), ["美食"])
    }
}
