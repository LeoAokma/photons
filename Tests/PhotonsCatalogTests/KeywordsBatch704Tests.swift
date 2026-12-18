import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 704 — `Catalog.keywords(forAssets:)` 分块单查询，逐条结果与 `keywords(forAsset:)` 等价。
final class KeywordsBatch704Tests: XCTestCase {

    private var workDir: URL!
    private var catalog: Catalog!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-keywords-batch-704-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let pkgURL = workDir.appendingPathComponent("kws704.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for i in 0..<420 {
                let id = "a\(i)"
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, width, height, rating, flag, color_label,
                                       develop_json, develop_version, render_version, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 12345, 1700000000,
                           ?, 4000, 3000, 0, 'none', 'none', '{}', 1, 1, '2026-01-01T00:00:00Z', 0)
                    """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-\(id)"])
            }
        }
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    func testBatchMatchesPerAssetAndCoversAllRequested() throws {
        XCTAssertEqual(try catalog.addKeywords(["Travel", "food"], toAssets: ["a0"]), 2)
        XCTAssertEqual(try catalog.addKeywords(["Street"], toAssets: ["a399"]), 1)
        XCTAssertEqual(try catalog.addKeywords(["food", "Travel"], toAssets: ["a419"]), 2)

        let ids = (0..<420).map { "a\($0)" } + ["missing-id", "a0"]
        let batch = try catalog.keywords(forAssets: ids)

        XCTAssertEqual(batch.count, 421)
        for id in ids {
            XCTAssertEqual(batch[id], try catalog.keywords(forAsset: id), "mismatch for \(id)")
        }
        XCTAssertEqual(batch["a0"], ["food", "Travel"])
        XCTAssertEqual(batch["a399"], ["Street"])
        XCTAssertEqual(batch["a419"], ["food", "Travel"])
        XCTAssertEqual(batch["missing-id"], [])
        XCTAssertEqual(batch["a1"], [])
    }

    func testEmptyInput() throws {
        XCTAssertEqual(try catalog.keywords(forAssets: []), [:])
    }
}
