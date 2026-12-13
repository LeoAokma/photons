import Foundation
import GRDB

/// Runs inside the same destination transaction as the asset merge. Source IDs
/// can collide even for unrelated rows when one library started as a copy.
enum MergeCollections {
    static func copy(from source: Database, into db: Database,
                     assets: [String: String], roots: [String: String]) throws {
        try albums(source, db, assets)
        try keywords(source, db, assets)
        try presets(source, db)
        try imports(source, db, assets, roots)
    }

    private static func unique(_ name: String, in names: inout Set<String>) -> String {
        var candidate = name
        var suffix = 2
        while !names.insert(candidate.lowercased()).inserted {
            candidate = "\(name) (\(suffix))"
            suffix += 1
        }
        return candidate
    }

    private static func albums(_ source: Database, _ db: Database, _ assets: [String: String]) throws {
        var names = Set(try String.fetchAll(db, sql: "SELECT name FROM albums").map { $0.lowercased() })
        let start = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sort), -1) + 1 FROM albums") ?? 0
        let albums = try Album.fetchAll(source, sql: "SELECT * FROM albums ORDER BY sort, name COLLATE NOCASE, id")
        var ids: [String: String] = [:]
        for (index, album) in albums.enumerated() {
            let prefix = album.id.hasPrefix(LibraryMerge.albumPrefix) ? LibraryMerge.albumPrefix : ""
            let copy = Album(id: prefix + UUID().uuidString, name: unique(album.name, in: &names),
                             sort: start + index, createdAt: album.createdAt)
            try copy.insert(db)
            ids[album.id] = copy.id
        }
        // The source sort order does not require parents to precede their children.
        for album in albums {
            if let parent = album.parentId.flatMap({ ids[$0] }), let child = ids[album.id] {
                try db.execute(sql: "UPDATE albums SET parent_id=? WHERE id=?", arguments: [parent, child])
            }
        }
        let members = try Row.fetchCursor(source, sql: """
            SELECT album_id, asset_id FROM album_assets ORDER BY album_id, position, asset_id
            """)
        let add = try db.makeStatement(sql: """
            INSERT INTO album_assets(album_id, asset_id, position) VALUES (?,?,?)
            ON CONFLICT(album_id, asset_id) DO NOTHING
            """)
        var last: String?
        var position = 0
        while let row = try members.next() {
            guard let album = ids[try row.decode(String.self, forColumn: "album_id")], let asset = assets[try row.decode(String.self, forColumn: "asset_id")] else { continue }
            if album != last { last = album; position = 0 }
            try add.execute(arguments: [album, asset, position])
            position += db.changesCount
        }
    }

    private static func keywords(_ source: Database, _ db: Database, _ assets: [String: String]) throws {
        var byName: [String: String] = [:]
        for tag in try Keyword.fetchAll(db) { byName[tag.name] = tag.id }
        var ids: [String: String] = [:]
        var parents: [(String, String)] = []
        for tag in try Keyword.fetchAll(source) {
            if let existing = byName[tag.name] {
                ids[tag.id] = existing
                continue // An existing keyword keeps its destination hierarchy.
            }
            let id = UUID().uuidString
            try Keyword(id: id, name: tag.name, parentId: nil).insert(db)
            ids[tag.id] = id
            byName[tag.name] = id
            if let parent = tag.parentId { parents.append((id, parent)) }
        }
        for (child, oldParent) in parents {
            if let parent = ids[oldParent], child != parent {
                try db.execute(sql: "UPDATE keywords SET parent_id=? WHERE id=?", arguments: [parent, child])
            }
        }
        let links = try Row.fetchCursor(source, sql: "SELECT asset_id, keyword_id FROM photo_keywords")
        let add = try db.makeStatement(sql: """
            INSERT INTO photo_keywords(asset_id, keyword_id) VALUES (?,?)
            ON CONFLICT(asset_id, keyword_id) DO NOTHING
            """)
        while let row = try links.next() {
            if let asset = assets[try row.decode(String.self, forColumn: "asset_id")], let tag = ids[try row.decode(String.self, forColumn: "keyword_id")] {
                try add.execute(arguments: [asset, tag])
            }
        }
    }

    private static func presets(_ source: Database, _ db: Database) throws {
        var names = Set(try String.fetchAll(db, sql: "SELECT name FROM presets").map { $0.lowercased() })
        let hasDefault = try Int.fetchOne(db, sql: "SELECT 1 FROM presets WHERE is_default=1") != nil
        let rows = try Row.fetchCursor(source, sql: "SELECT * FROM presets ORDER BY name COLLATE NOCASE")
        while let row = try rows.next() {
            let oldName: String = try row.decode(String.self, forColumn: "name")
            let name = unique(oldName, in: &names)
            var json: String = try row.decode(String.self, forColumn: "develop_json")
            // The menu reads the name from the envelope. Change only that key,
            // retaining unknown fields and keeping unreadable blobs recoverable.
            if name != oldName {
                json = try String.fetchOne(db, sql: "SELECT json_set(?, '$.name', ?) WHERE json_valid(?)",
                                           arguments: [json, name, json]) ?? json
            }
            let makeDefault = try !hasDefault && row.decode(Bool.self, forColumn: "is_default")
            try db.execute(sql: """
                INSERT INTO presets(id, name, develop_json, is_default, created_at, updated_at)
                VALUES (?,?,?,?,?,?)
                """, arguments: [UUID().uuidString, name, json, makeDefault,
                                 try row.decode(String.self, forColumn: "created_at") as String, try row.decode(String.self, forColumn: "updated_at") as String])
        }
    }

    private static func imports(_ source: Database, _ db: Database,
                                _ assets: [String: String], _ roots: [String: String]) throws {
        var sessions: [String: String] = [:]
        for var session in try ImportSession.fetchAll(source) {
            let oldID = session.id
            session.id = UUID().uuidString
            session.sourceRootId = session.sourceRootId.flatMap { roots[$0] }
            if session.state == .running {
                session.state = .failed
                session.finishedAt = ISO8601.now()
                session.errorMessage = session.errorMessage ?? "Import incomplete at library merge"
            }
            try session.insert(db)
            sessions[oldID] = session.id
        }
        let files = try ImportFile.fetchCursor(source)
        while var file = try files.next() {
            guard let session = sessions[file.sessionId] else { throw CocoaError(.fileReadCorruptFile) }
            file.sessionId = session
            // Deleted originals can leave a ledger row without a live asset.
            file.assetId = file.assetId.flatMap { assets[$0] }
            try file.insert(db)
        }
    }
}
