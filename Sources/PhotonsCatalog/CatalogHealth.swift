import Foundation
import GRDB

/// 639 — a read-only snapshot of the catalog's on-disk health: SQLite's own quick check,
/// foreign-key violations, page/freelist numbers and the row counts that describe the library.
public struct CatalogHealth: Sendable, Equatable {
    public let integrityOK: Bool
    public let foreignKeyViolations: Int
    public let pageCount: Int
    public let pageSize: Int
    public let freelistCount: Int
    public let liveAssets: Int
    public let deletedAssets: Int
    public let assetRows: Int
    public let histogramRows: Int
    public let historyRows: Int
    public let keywordRows: Int
    public let photoKeywordRows: Int
    public let albumRows: Int
    public let savedFilters: Int
    public let missingAssets: Int

    public init(integrityOK: Bool, foreignKeyViolations: Int,
                pageCount: Int, pageSize: Int, freelistCount: Int,
                liveAssets: Int, deletedAssets: Int, assetRows: Int,
                histogramRows: Int, historyRows: Int,
                keywordRows: Int, photoKeywordRows: Int, albumRows: Int,
                savedFilters: Int = 0, missingAssets: Int = 0) {
        self.integrityOK = integrityOK
        self.foreignKeyViolations = foreignKeyViolations
        self.pageCount = pageCount
        self.pageSize = pageSize
        self.freelistCount = freelistCount
        self.liveAssets = liveAssets
        self.deletedAssets = deletedAssets
        self.assetRows = assetRows
        self.histogramRows = histogramRows
        self.historyRows = historyRows
        self.keywordRows = keywordRows
        self.photoKeywordRows = photoKeywordRows
        self.albumRows = albumRows
        self.savedFilters = savedFilters
        self.missingAssets = missingAssets
    }
}

extension Catalog {
    /// One read-only pass: quick_check + foreign_key_check + page/freelist + table row counts.
    public func health() throws -> CatalogHealth {
        try dbQueue.read { db in
            let quick = try String.fetchOne(db, sql: "PRAGMA quick_check") ?? ""
            let fkViolations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").count
            let pageCount = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
            let pageSize = try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0
            let freelistCount = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0

            func count(_ table: String) throws -> Int {
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
            }
            let live = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assets WHERE deleted = 0") ?? 0
            let deleted = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assets WHERE deleted != 0") ?? 0
            let assets = try count("assets")
            let missing = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assets WHERE deleted = 0 AND missing != 0") ?? 0

            return CatalogHealth(
                integrityOK: quick == "ok",
                foreignKeyViolations: fkViolations,
                pageCount: pageCount,
                pageSize: pageSize,
                freelistCount: freelistCount,
                liveAssets: live,
                deletedAssets: deleted,
                assetRows: assets,
                histogramRows: try count("asset_histograms"),
                historyRows: try count("asset_history"),
                keywordRows: try count("keywords"),
                photoKeywordRows: try count("photo_keywords"),
                albumRows: try count("albums"),
                savedFilters: try count("saved_filters"),
                missingAssets: missing)
        }
    }

    /// 释放连接内存 → `PRAGMA optimize` → `VACUUM`；返回 VACUUM 之后的 health()。
    @discardableResult
    public func vacuum() throws -> CatalogHealth {
        // Idle pool readers can hold shared locks that stop VACUUM from getting its exclusive lock.
        dbQueue.releaseMemory()
        try dbQueue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA optimize")
            try db.execute(sql: "VACUUM")
        }
        return try health()
    }
}
