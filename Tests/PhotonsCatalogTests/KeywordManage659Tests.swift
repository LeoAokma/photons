import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 659 — 关键词管理：renameKeyword / deleteKeyword（子词重挂）/ pruneUnusedKeywords。
final class KeywordManage659Tests: XCTestCase {

    private var workDir: URL!
    private var catalog: Catalog!
    private var a1 = "a1"
    private var a2 = "a2"

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-keyword-659-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let pkg = workDir.appendingPathComponent("keywords.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkg)
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for id in [a1, a2] {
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

    func testRenameKeywordKeepsLinksAndValidates() throws {
        XCTAssertEqual(try catalog.addKeywords(["旅行", "夜景"], toAssets: [a1, a2]), 4)
        let before = try countMap()["旅行"]
        XCTAssertEqual(before, 2)

        XCTAssertTrue(try catalog.renameKeyword(from: "旅行", to: "  出行 "))
        let after = try countMap()
        XCTAssertEqual(after["出行"], before)
        XCTAssertNil(after["旅行"])
        XCTAssertEqual(after["夜景"], 2)

        XCTAssertFalse(try catalog.renameKeyword(from: "不存在", to: "x"))

        XCTAssertThrowsError(try catalog.renameKeyword(from: "出行", to: "夜景")) { error in
            XCTAssertEqual(error as? KeywordError, .duplicateName)
        }

        XCTAssertTrue(try catalog.renameKeyword(from: "出行", to: "出行"))

        XCTAssertThrowsError(try catalog.renameKeyword(from: "出行", to: "   ")) { error in
            XCTAssertEqual(error as? KeywordError, .emptyName)
        }
    }

    func testDeleteKeywordRemovesLinksButReparentsChildren() throws {
        try catalog.dbQueue.write { db in
            try db.execute(sql: "INSERT INTO keywords(id, name, parent_id) VALUES('p1', '夜景', NULL)")
            try db.execute(sql: "INSERT INTO keywords(id, name, parent_id) VALUES('c1', '城市夜景', 'p1')")
        }
        XCTAssertEqual(try catalog.addKeywords(["夜景"], toAssets: [a1]), 1)

        XCTAssertTrue(try catalog.deleteKeyword(name: "夜景"))

        let linkCount = try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM photo_keywords WHERE keyword_id = 'p1'")
        }
        XCTAssertEqual(linkCount, 0)

        let row = try catalog.dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT name, parent_id FROM keywords WHERE id = 'c1'")
        }
        XCTAssertNotNil(row, "子词 c1 不应被级联删掉")
        XCTAssertEqual(row?["name"] as String?, "城市夜景")
        XCTAssertNil(row?["parent_id"] as String?, "c1 应重挂到 p1 的 parent（NULL）")

        let gone = try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM keywords WHERE id = 'p1'")
        }
        XCTAssertEqual(gone, 0)

        XCTAssertFalse(try catalog.deleteKeyword(name: "夜景"))
    }

    func testPruneUnusedKeywords() throws {
        XCTAssertEqual(try catalog.addKeywords(["旅行"], toAssets: [a1]), 1)
        try catalog.dbQueue.write { db in
            try db.execute(sql: "INSERT INTO keywords(id, name, parent_id) VALUES('orphan1', '孤儿1', NULL)")
            try db.execute(sql: "INSERT INTO keywords(id, name, parent_id) VALUES('orphanParent', '孤儿父', NULL)")
            try db.execute(sql: "INSERT INTO keywords(id, name, parent_id) VALUES('child', '孤儿子', 'orphanParent')")
        }

        XCTAssertEqual(try catalog.pruneUnusedKeywords(), 2)
        let idsAfterFirst = try catalog.dbQueue.read { db -> Set<String> in
            Set(try String.fetchAll(db, sql: "SELECT id FROM keywords"))
        }
        XCTAssertFalse(idsAfterFirst.contains("orphan1"))
        XCTAssertFalse(idsAfterFirst.contains("child"))
        XCTAssertTrue(idsAfterFirst.contains("orphanParent"))
        let namesAfterFirst = try catalog.dbQueue.read { db -> Set<String> in
            Set(try String.fetchAll(db, sql: "SELECT name FROM keywords"))
        }
        XCTAssertTrue(namesAfterFirst.contains("旅行"))

        XCTAssertEqual(try catalog.pruneUnusedKeywords(), 1)
        let idsAfterSecond = try catalog.dbQueue.read { db -> Set<String> in
            Set(try String.fetchAll(db, sql: "SELECT id FROM keywords"))
        }
        XCTAssertFalse(idsAfterSecond.contains("orphanParent"))
        XCTAssertEqual(try countMap(), ["旅行": 1])

        XCTAssertEqual(try catalog.pruneUnusedKeywords(), 0)
    }
}
