import Foundation
import GRDB

/// 一个仍被引用的关键词及其（未删除）资产数。`keywordCounts()` 只返回 `assetCount > 0` 的行。
public struct KeywordCount: Sendable, Equatable {
    public let id: String
    public let name: String
    public let assetCount: Int

    public init(id: String = "", name: String, assetCount: Int) {
        self.id = id
        self.name = name
        self.assetCount = assetCount
    }

    /// 兼容 717 之前只按 name/assetCount 构造并比较的调用方；id 不参与相等判定。
    public static func == (lhs: KeywordCount, rhs: KeywordCount) -> Bool {
        lhs.name == rhs.name && lhs.assetCount == rhs.assetCount
    }
}

/// 关键词写操作（改名）的错误。
public enum KeywordError: LocalizedError, Equatable {
    case emptyName
    case duplicateName

    public var errorDescription: String? {
        switch self {
        case .emptyName: return "keyword name cannot be empty"
        case .duplicateName: return "keyword name already exists"
        }
    }
}

extension Catalog {

    /// 每个仍存在的关键词及其（未删除）资产数；只列 count > 0，按 count 降序、name 升序。
    public func keywordCounts() throws -> [KeywordCount] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT k.id AS id, k.name AS name, COUNT(DISTINCT a.id) AS n
                FROM keywords k
                JOIN photo_keywords pk ON pk.keyword_id = k.id
                JOIN assets a ON a.id = pk.asset_id AND a.deleted = 0
                GROUP BY k.id
                HAVING n > 0
                ORDER BY n DESC, k.name ASC
                """).map { KeywordCount(id: $0["id"], name: $0["name"], assetCount: $0["n"]) }
        }
    }

    /// 698 — keyword names attached to one asset, ordered case-insensitively; unknown id / none → [].
    public func keywords(forAsset id: String) throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: """
                SELECT k.name
                FROM photo_keywords pk
                JOIN keywords k ON k.id = pk.keyword_id
                WHERE pk.asset_id = ?
                ORDER BY k.name COLLATE NOCASE ASC
                """, arguments: [id])
        }
    }

    /// 699/704 — keyword names for many assets at once (same per-asset order as `keywords(forAsset:)`);
    /// one chunked SQL query instead of one query per id; every requested id gets an entry.
    public func keywords(forAssets ids: [String]) throws -> [String: [String]] {
        guard !ids.isEmpty else { return [:] }
        let unique = Array(Set(ids))
        var out: [String: [String]] = [:]
        try dbQueue.read { db in
            for chunk in SQLChunk.chunks(unique) {
                let rows = try Row.fetchAll(db, sql: """
                    SELECT pk.asset_id AS aid, k.name AS name
                    FROM photo_keywords pk
                    JOIN keywords k ON k.id = pk.keyword_id
                    WHERE pk.asset_id IN (\(SQLChunk.marks(chunk.count)))
                    ORDER BY k.name COLLATE NOCASE ASC
                    """, arguments: StatementArguments(chunk))
                for row in rows {
                    out[row["aid"], default: []].append(row["name"])
                }
            }
        }
        for id in unique where out[id] == nil { out[id] = [] }
        return out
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

    /// 精确匹配（与 add/remove 的 name 规则一致：trim 空白/换行、不改大小写）。
    /// old 不存在 → false；新名 trim 后为空 → throw .emptyName；新名已被另一行占用 → throw .duplicateName；
    /// 成功改名（新名==旧名同拼写也允许）保留 id/photo_keywords/parent_id，返回 true。
    @discardableResult
    public func renameKeyword(from oldName: String, to rawNewName: String) throws -> Bool {
        let old = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty else { throw KeywordError.emptyName }
        guard !old.isEmpty else { return false }
        return try dbQueue.write { db -> Bool in
            guard let id = try String.fetchOne(db, sql: "SELECT id FROM keywords WHERE name = ?",
                                               arguments: [old]) else { return false }
            if let occupant = try String.fetchOne(db, sql: "SELECT id FROM keywords WHERE name = ?",
                                                  arguments: [new]), occupant != id {
                throw KeywordError.duplicateName
            }
            try db.execute(sql: "UPDATE keywords SET name = ? WHERE id = ?", arguments: [new, id])
            return true
        }
    }

    /// 删除一个关键词行（photo_keywords 由 FK ON DELETE CASCADE 连带清掉）；删除前把它的子词
    /// （parent_id = 该行 id 的关键词）重挂到它自己的 parent_id（可能为 NULL），**不要**让
    /// `parent_id ON DELETE CASCADE` 把整棵子树一起删掉。返回是否删到了行；名字不存在 → false。
    @discardableResult
    public func deleteKeyword(name: String) throws -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return try dbQueue.write { db -> Bool in
            guard let id = try String.fetchOne(db, sql: "SELECT id FROM keywords WHERE name = ?",
                                               arguments: [trimmed]) else { return false }
            try db.execute(sql: """
                UPDATE keywords
                SET parent_id = (SELECT parent_id FROM keywords WHERE id = ?)
                WHERE parent_id = ?
                """, arguments: [id, id])
            try db.execute(sql: "DELETE FROM keywords WHERE id = ?", arguments: [id])
            return true
        }
    }

    /// 清理孤儿关键词：没有 photo_keywords 引用、且不是任何其它关键词的 parent_id 的 keywords 行，
    /// 单次事务删除并返回删除行数。
    @discardableResult
    public func pruneUnusedKeywords() throws -> Int {
        try dbQueue.write { db -> Int in
            // 先物化待删集合，避免同一条 DELETE 里的自引用 NOT EXISTS 受删除顺序影响。
            let ids = try String.fetchAll(db, sql: """
                SELECT k.id FROM keywords k
                WHERE NOT EXISTS (SELECT 1 FROM photo_keywords pk WHERE pk.keyword_id = k.id)
                  AND NOT EXISTS (SELECT 1 FROM keywords c WHERE c.parent_id = k.id)
                """)
            guard !ids.isEmpty else { return 0 }
            var deleted = 0
            for chunk in SQLChunk.chunks(ids) {
                try db.execute(sql: """
                    DELETE FROM keywords WHERE id IN (\(SQLChunk.marks(chunk.count)))
                    """, arguments: StatementArguments(chunk))
                deleted += db.changesCount
            }
            return deleted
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
