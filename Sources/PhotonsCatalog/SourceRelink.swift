import Foundation
import GRDB
import PhotonsFileAccess
import PhotonsLocalization

public enum SourceRelinkError: LocalizedError, Equatable {
    case changed, inUse, noMatch
    case mismatch(String)

    public var errorDescription: String? {
        switch self {
        case .changed: return L10n.tr("source.relinkChanged")
        case .inUse: return L10n.tr("source.relinkInUse")
        case .noMatch: return L10n.tr("source.relinkNoMatch")
        case .mismatch(let path): return L10n.tr("source.relinkMismatch", path)
        }
    }
}

/// Holds the selected grant through confirmation. Discarding the plan leaves
/// the library unchanged. Applying it revalidates both the folder and the rows.
public struct SourceRelinkPlan {
    public let missingCount: Int
    public let unverifiedCount: Int
    fileprivate let commit: () throws -> SourceRoot

    @discardableResult
    public func apply() throws -> SourceRoot { try commit() }
}

extension Catalog {
    /// Include virtual copies and hidden stack members. Reading only location and
    /// identity lets ratings and edits change while an external drive is being read.
    private struct RelinkRow: FetchableRecord, Decodable, Equatable {
        let id: String
        let path: String
        let hash: String
        var pending: Bool { hash.hasPrefix(LightroomMigration.pendingHash) }

        static func rows(_ db: Database, root: String) throws -> [Self] {
            try fetchAll(db, sql: """
                SELECT id, rel_path AS path, content_hash AS hash FROM assets
                WHERE source_root_id=? AND deleted=0 ORDER BY rel_path, id
                """, arguments: [root])
        }
    }

    /// Only a user-selected replacement may change the volume identity. Reconnect
    /// continues to require the original volume. Never import or move any files.
    public func prepareSourceRelink(id: String, to selected: URL, progress: Progress? = nil) throws -> SourceRelinkPlan {
        guard let original = try root(id: id), original.managementMode == .reference,
              original.status == .offline else { throw SourceRelinkError.changed }
        let grant = FileAccess(selected)
        let folder = selected.standardizedFileURL
        let fm = FileManager.default
        guard folder.isFileURL, fm.isReadableFile(atPath: folder.path),
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        else { throw SourceConnectionError.unavailable }
        let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .fileResourceIdentifierKey]
        let identity = try folder.resourceValues(forKeys: keys)
        let base = folder.resolvingSymlinksInPath()
        let others = try roots().filter { $0.id != id && $0.managementMode == .reference }
        let sensitive = (try? base.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames) ?? true
        for other in others {
            let path = URL(fileURLWithPath: other.pathHint, isDirectory: true).resolvingSymlinksInPath().path
            if path == base.path || (!sensitive && path.caseInsensitiveCompare(base.path) == .orderedSame) {
                throw SourceRelinkError.inUse
            }
        }

        let rows = try dbQueue.read { try RelinkRow.rows($0, root: id) }
        let files = Dictionary(grouping: rows, by: \.path)
        progress?.totalUnitCount = Int64(files.count)
        var missing = [String]()
        var recovered: [(id: String, hash: String, size: Int, mtime: Double)] = []
        // No database transaction or volume event lock during potentially long reads.
        for path in files.keys.sorted() {
            guard progress?.isCancelled != true, !isClosed else { throw CancellationError() }
            defer { progress?.completedUnitCount += 1 }
            guard let entries = files[path], !path.isEmpty, !path.hasPrefix("/"),
                  !path.split(separator: "/").contains("..") else { throw SourceRelinkError.noMatch }
            let file = folder.appendingPathComponent(path)
            guard Self.path(base.path, contains: file.resolvingSymlinksInPath().path) else {
                throw SourceRelinkError.mismatch(path)
            }
            guard fm.fileExists(atPath: file.path) else {
                missing.append(contentsOf: entries.map(\.id))
                continue
            }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard values.isRegularFile == true else { throw SourceRelinkError.mismatch(path) }
            let hash = try autoreleasepool { try FileHasher.sha256(of: file, progress: progress) }
            for entry in entries {
                if entry.pending {
                    recovered.append((entry.id, hash, values.fileSize ?? 0,
                                      values.contentModificationDate?.timeIntervalSince1970 ?? 0))
                } else if hash != entry.hash {
                    throw SourceRelinkError.mismatch(path)
                }
            }
        }
        guard missing.count < rows.count else { throw SourceRelinkError.noMatch }
        let bookmark = try FileAccessStore.bookmark(for: selected)
        var updated = original
        updated.bookmark = bookmark
        updated.volumeUuid = identity.volumeUUIDString
        updated.pathHint = folder.path
        updated.displayName = folder.lastPathComponent
        updated.status = .online

        return SourceRelinkPlan(missingCount: missing.count, unverifiedCount: recovered.count) {
            [updated, missing, recovered] in
            guard progress?.isCancelled != true, !self.isClosed else { throw CancellationError() }
            var fresh = folder
            fresh.removeAllCachedResourceValues()
            let now = try fresh.resourceValues(forKeys: keys)
            guard now.volumeUUIDString == identity.volumeUUIDString,
                  identity.fileResourceIdentifier?.isEqual(now.fileResourceIdentifier) != false,
                  fresh.resolvingSymlinksInPath().path == base.path
            else { throw SourceRelinkError.changed }
            return try self.sourceConnectionLock.withLock {
                guard progress?.isCancelled != true else { throw CancellationError() }
                // Reject a concurrent reconnect, import, root removal or second relink.
                try self.dbQueue.write { db in
                    let current = try SourceRoot.fetchAll(db)
                    guard current.first(where: { $0.id == id }) == original,
                          Set(current.filter { $0.id != id && $0.managementMode == .reference }.map(\.pathHint))
                            == Set(others.map(\.pathHint)),
                          try RelinkRow.rows(db, root: id) == rows else { throw SourceRelinkError.changed }
                    try updated.update(db)
                    try db.execute(sql: "UPDATE assets SET missing=0 WHERE source_root_id=? AND deleted=0 AND missing=1",
                                   arguments: [id])
                    try Self.setMissing(true, ids: missing, in: db)
                    for file in recovered {
                        try db.execute(sql: "UPDATE assets SET content_hash=?, size=?, mtime=? WHERE id=?",
                                       arguments: [file.hash, file.size, file.mtime, file.id])
                    }
                    guard progress?.isCancelled != true else { throw CancellationError() }
                }
                self.keepSourceAccess(grant, for: id)
                FileAccessStore.shared.rememberBookmark(bookmark, for: selected)
                return updated
            }
        }
    }

    /// Counts include hidden stack members and ignore the browser filter.
    public func missingOriginalCount(rootID: String? = nil) throws -> Int {
        try dbQueue.read { db in
            let rows = Asset.filter(sql: "deleted=0 AND missing=1")
            if let rootID { return try rows.filter(sql: "source_root_id=?", arguments: [rootID]).fetchCount(db) }
            return try rows.fetchCount(db)
        }
    }
}
