import Foundation
import GRDB

/// 一个仍被引用的关键词及其（未删除）资产数。`keywordCounts()` 只返回 `assetCount > 0` 的行。
public struct KeywordCount: Sendable, Equatable {
    public let name: String
    public let assetCount: Int

    public init(name: String, assetCount: Int) {
        self.name = name
        self.assetCount = assetCount
    }
}

extension Catalog {

    /// 每个仍存在的关键词及其（未删除）资产数；只列 count > 0，按 count 降序、name 升序。
    public func keywordCounts() throws -> [KeywordCount] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT k.name AS name, COUNT(DISTINCT a.id) AS n
                FROM keywords k
                JOIN photo_keywords pk ON pk.keyword_id = k.id
                JOIN assets a ON a.id = pk.asset_id AND a.deleted = 0
                GROUP BY k.id
                HAVING n > 0
                ORDER BY n DESC, k.name ASC
                """).map { KeywordCount(name: $0["name"], assetCount: $0["n"]) }
        }
    }

    /// 给多个资产加关键词；name 先 trim 空白/换行、丢空串、去重（保首次出现顺序）。
    /// 不存在的 asset id 静默跳过（INSERT…SELECT FROM assets）。返回新增的 link 数。
    @discardableResult
    public func addKeywords(_ names: [String], toAssets ids: [String]) throws -> Int {
        let normalized = Self.normalizedKeywords(names)
        guard !normalized.isEmpty, !ids.isEmpty else { return 0 }
        return try dbQueue.write { db -> Int in
            var added = 0
            for name in normalized {
                let keywordID = try Self.keywordID(db, name: name)
                for chunk in SQLChunk.chunks(ids) {
                    try db.execute(sql: """
                        INSERT OR IGNORE INTO photo_keywords(asset_id, keyword_id)
                        SELECT id, ? FROM assets WHERE id IN (\(SQLChunk.marks(chunk.count)))
                        """, arguments: StatementArguments([keywordID] + chunk))
                    added += db.changesCount
                }
            }
            return added
        }
    }

    /// 从多个资产移除关键词（name 归一化同上；未知关键词静默跳过）。返回删除的 link 数。
    /// **不删 `keywords` 行**（孤儿 keyword 不出现在 keywordCounts 中；清理另议）。
    @discardableResult
    public func removeKeywords(_ names: [String], fromAssets ids: [String]) throws -> Int {
        let normalized = Self.normalizedKeywords(names)
        guard !normalized.isEmpty, !ids.isEmpty else { return 0 }
        return try dbQueue.write { db -> Int in
            var keywordIDs: [String] = []
            for chunk in SQLChunk.chunks(normalized) {
                keywordIDs += try String.fetchAll(db, sql: """
                    SELECT id FROM keywords WHERE name IN (\(SQLChunk.marks(chunk.count)))
                    """, arguments: StatementArguments(chunk))
            }
            var removed = 0
            for keywordID in keywordIDs {
                for chunk in SQLChunk.chunks(ids) {
                    try db.execute(sql: """
                        DELETE FROM photo_keywords
                        WHERE keyword_id = ? AND asset_id IN (\(SQLChunk.marks(chunk.count)))
                        """, arguments: StatementArguments([keywordID] + chunk))
                    removed += db.changesCount
                }
            }
            return removed
        }
    }

    /// 替换一个资产的全部关键词；返回该资产最终的关键词条数（未知 asset 返回 0，不抛错）。
    @discardableResult
    public func setKeywords(_ names: [String], forAsset id: String) throws -> Int {
        let normalized = Self.normalizedKeywords(names)
        return try dbQueue.write { db -> Int in
            guard try Int.fetchOne(db, sql: "SELECT 1 FROM assets WHERE id = ?",
                                   arguments: [id]) != nil else { return 0 }
            try db.execute(sql: "DELETE FROM photo_keywords WHERE asset_id = ?", arguments: [id])
            var inserted = 0
            for name in normalized {
                let keywordID = try Self.keywordID(db, name: name)
                try db.execute(sql: "INSERT OR IGNORE INTO photo_keywords(asset_id, keyword_id) VALUES(?, ?)",
                               arguments: [id, keywordID])
                inserted += db.changesCount
            }
            return inserted
        }
    }

    /// 精确匹配（同 `ImportService.keywordID`）：trim 空白/换行、丢空串、去重保序，不改大小写。
    static func normalizedKeywords(_ names: [String]) -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            if seen.insert(name).inserted { out.append(name) }
        }
        return out
    }

    static func keywordID(_ db: Database, name: String) throws -> String {
        if let id = try String.fetchOne(db, sql: "SELECT id FROM keywords WHERE name = ?",
                                        arguments: [name]) {
            return id
        }
        let id = UUID().uuidString
        try db.execute(sql: "INSERT INTO keywords(id, name, parent_id) VALUES(?, ?, NULL)",
                       arguments: [id, name])
        return id
    }
}
