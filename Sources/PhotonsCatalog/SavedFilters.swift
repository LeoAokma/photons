import Foundation
import GRDB

/// 命名保存的筛选（643）。`filterJSON` 是不透明字符串，由调用方/UI 自行约定编码格式。
public struct SavedFilter: Sendable, Equatable {
    public let id: String
    public let name: String
    public let filterJSON: String
    public let sort: String?
    public let createdAt: String

    public init(id: String, name: String, filterJSON: String, sort: String?, createdAt: String) {
        self.id = id
        self.name = name
        self.filterJSON = filterJSON
        self.sort = sort
        self.createdAt = createdAt
    }
}

public enum SavedFilterError: LocalizedError, Equatable {
    case emptyName
    case duplicateName

    public var errorDescription: String? {
        switch self {
        case .emptyName: return "saved filter name is empty"
        case .duplicateName: return "saved filter name already exists"
        }
    }
}

extension Catalog {

    /// All saved filters, ordered by name (NOCASE) ascending.
    public func savedFilters() throws -> [SavedFilter] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, name, filter_json, sort, created_at
                FROM saved_filters
                ORDER BY name COLLATE NOCASE ASC
                """).map {
                    SavedFilter(
                        id: $0["id"],
                        name: $0["name"],
                        filterJSON: $0["filter_json"],
                        sort: $0["sort"],
                        createdAt: $0["created_at"]
                    )
                }
        }
    }

    /// Look up one saved filter by name: trims whitespace/newlines, matches case-insensitively (NOCASE).
    /// Empty/whitespace-only name or no match → nil.
    public func savedFilter(named rawName: String) throws -> SavedFilter? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return try dbQueue.read { db in
            try Row.fetchOne(db, sql: """
                SELECT id, name, filter_json, sort, created_at
                FROM saved_filters
                WHERE name = ? COLLATE NOCASE
                LIMIT 1
                """, arguments: [name]).map {
                    SavedFilter(
                        id: $0["id"],
                        name: $0["name"],
                        filterJSON: $0["filter_json"],
                        sort: $0["sort"],
                        createdAt: $0["created_at"]
                    )
                }
        }
    }

    /// Upsert by name (NOCASE): trim whitespace/newlines; empty → throw `emptyName`.
    /// Existing row: update filter_json/sort (and name to the trimmed spelling), keep its id & created_at.
    /// New row: fresh UUID id, ISO8601.now() created_at.
    @discardableResult
    public func saveNamedFilter(name rawName: String, filterJSON: String, sort: String? = nil) throws -> SavedFilter {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw SavedFilterError.emptyName }
        return try dbQueue.write { db in
            if let row = try Row.fetchOne(db, sql: """
                SELECT id, created_at FROM saved_filters WHERE name = ? COLLATE NOCASE
                """, arguments: [name]) {
                let id: String = row["id"]
                let createdAt: String = row["created_at"]
                try db.execute(sql: """
                    UPDATE saved_filters
                       SET name = ?, filter_json = ?, sort = ?
                     WHERE id = ?
                    """, arguments: [name, filterJSON, sort, id])
                return SavedFilter(id: id, name: name, filterJSON: filterJSON,
                                   sort: sort, createdAt: createdAt)
            }
            let id = UUID().uuidString
            let createdAt = ISO8601.now()
            try db.execute(sql: """
                INSERT INTO saved_filters(id, name, filter_json, sort, created_at)
                VALUES(?, ?, ?, ?, ?)
                """, arguments: [id, name, filterJSON, sort, createdAt])
            return SavedFilter(id: id, name: name, filterJSON: filterJSON,
                               sort: sort, createdAt: createdAt)
        }
    }

    /// Rename the row currently named `oldName` (NOCASE match) to `newName` (trimmed).
    /// - old missing → nil
    /// - trimmed newName empty → throw `.emptyName`
    /// - another row already uses newName (NOCASE) → throw `.duplicateName`
    /// - renaming to the same spelling (case-insensitively same row) → succeeds, returns row,
    ///   name updated to trimmed spelling; id/filter_json/sort/created_at unchanged.
    @discardableResult
    public func renameNamedFilter(from oldName: String, to rawNewName: String) throws -> SavedFilter? {
        let newName = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        return try dbQueue.write { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT id, name, filter_json, sort, created_at
                FROM saved_filters
                WHERE name = ? COLLATE NOCASE
                """, arguments: [oldName]) else { return nil }
            guard !newName.isEmpty else { throw SavedFilterError.emptyName }
            let id: String = row["id"]
            if let conflict = try Row.fetchOne(db, sql: """
                SELECT id FROM saved_filters WHERE name = ? COLLATE NOCASE
                """, arguments: [newName]) {
                let conflictID: String = conflict["id"]
                if conflictID != id { throw SavedFilterError.duplicateName }
            }
            try db.execute(sql: "UPDATE saved_filters SET name = ? WHERE id = ?",
                           arguments: [newName, id])
            return SavedFilter(
                id: id,
                name: newName,
                filterJSON: row["filter_json"],
                sort: row["sort"],
                createdAt: row["created_at"]
            )
        }
    }

    @discardableResult
    public func deleteNamedFilter(name: String) throws -> Bool {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM saved_filters WHERE name = ? COLLATE NOCASE",
                           arguments: [name])
            return db.changesCount > 0
        }
    }

    @discardableResult
    public func deleteNamedFilter(id: String) throws -> Bool {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM saved_filters WHERE id = ?", arguments: [id])
            return db.changesCount > 0
        }
    }
}
