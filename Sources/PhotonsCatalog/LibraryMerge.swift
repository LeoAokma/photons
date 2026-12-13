import Foundation
import GRDB
import PhotonsFileAccess
import PhotonsLocalization

/// Preflight reads private, consistent snapshots. The resulting ID maps are
/// reused at commit so the confirmation describes exactly the versions written.
public final class LibraryMerge {
    public typealias Progress = (Int, Int) throws -> Void
    public private(set) var duplicateCount = 0
    public private(set) var conflictCount = 0
    public private(set) var conflictAlbumName: String?
    public private(set) var addedCount = 0

    private struct Version: Hashable {
        var hash: String
        var edit: String
        var unavailable: Bool
    }
    private struct Input {
        let access: FileAccess
        let queue: DatabaseQueue
        var ids: [String: String] = [:]
        var added: Set<String> = []
    }
    private let scratch: URL
    private let replacing: URL?
    private var inputs: [Input] = []
    private var versions: [Version: [String]] = [:]
    private var conflicts: [String] = []
    private var baseline: [String: Version] = [:]
    private var total = 0
    private static var invalid: CatalogError { .fileOperationFailed(L10n.tr("libraryTransfer.invalidMerge")) }

    private init(replacing: URL?) throws {
        self.replacing = replacing
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    }
    deinit {
        for input in inputs { try? input.queue.close() }
        try? FileManager.default.removeItem(at: scratch)
    }

    public static func canonical(_ url: URL) -> URL {
        URL(fileURLWithPath: url.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: true)
    }

    public static func prepare(sources: [URL], replacing: URL? = nil,
                               progress: Progress = { _, _ in }) throws -> LibraryMerge {
        let target = replacing.map(canonical)
        var paths = sources.map(canonical)
        guard paths.count >= 2, Set(paths).count == paths.count else { throw invalid }
        if let target {
            guard let index = paths.firstIndex(of: target) else { throw invalid }
            paths.insert(paths.remove(at: index), at: 0)
        }
        let plan = try LibraryMerge(replacing: target)
        try progress(0, 0)
        for url in paths {
            let access = FileAccessStore.shared.access(to: url)
            let snapshot = try plan.snapshot(access.url)
            plan.inputs.append(Input(access: access, queue: snapshot))
            plan.total += try snapshot.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM assets") ?? 0 }
        }
        var processed = 0, priorHashes = Set<String>(), conflicts = Set<String>()
        for index in plan.inputs.indices {
            var input = plan.inputs[index]
            let existing = target != nil && index == 0
            var counts: [Version: Int] = [:]
            var currentHashes = Set<String>()
            try input.queue.read { db in
                try scan(db) { asset, version in
                    let ordinal = counts[version, default: 0]
                    counts[version] = ordinal + 1
                    if existing { plan.baseline[asset.id] = version }
                    let matches = plan.versions[version] ?? []
                    if ordinal < matches.count {
                        input.ids[asset.id] = matches[ordinal]
                        plan.duplicateCount += 1
                    } else {
                        let id = existing ? asset.id : UUID().uuidString
                        input.ids[asset.id] = id
                        plan.versions[version, default: []].append(id)
                        if !existing { input.added.insert(asset.id); plan.addedCount += 1 }
                    }
                    if !asset.deleted {
                        currentHashes.insert(version.hash)
                        if priorHashes.contains(version.hash) { conflicts.insert(version.hash) }
                    }
                    processed += 1
                    try progress(processed, plan.total)
                }
            }
            priorHashes.formUnion(currentHashes)
            plan.inputs[index] = input
        }
        let groups = Dictionary(grouping: plan.versions.keys.filter { conflicts.contains($0.hash) }, by: \.hash)
        for keys in groups.values where Set(keys.map(\.edit)).count > 1 {
            plan.conflictCount += 1
            for key in keys { plan.conflicts += plan.versions[key] ?? [] }
        }
        return plan
    }

    private func snapshot(_ url: URL) throws -> DatabaseQueue {
        let fm = FileManager.default
        let file = LibraryLayout(packageURL: url).databaseURL
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Self.invalid }
        let copy = scratch.appendingPathComponent(UUID().uuidString + ".db")
        let queue: DatabaseQueue
        if fm.fileExists(atPath: file.path + "-wal") {
            var config = Configuration()
            config.readonly = true
            let reader = try DatabaseQueue(path: file.path, configuration: config)
            queue = try DatabaseQueue(path: copy.path)
            try reader.backup(to: queue)
        } else {
            let stamp = try fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
            try fm.copyItem(at: file, to: copy)
            guard !fm.fileExists(atPath: file.path + "-wal"),
                  !fm.fileExists(atPath: file.path + "-journal"),
                  stamp == (try fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) else { throw Self.invalid }
            queue = try DatabaseQueue(path: copy.path)
        }
        let version = try queue.read { db -> Int in
            guard try db.tableExists("assets"), try db.tableExists("grdb_migrations"),
                  try db.tableExists("source_roots") else { throw Self.invalid }
            return try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        }
        guard version <= Schema.version else {
            throw CatalogError.libraryFromNewerVersion(found: version, supported: Schema.version)
        }
        if version < Schema.version { try Schema.migrate(queue) }
        return queue
    }

    private static func normalized(_ text: String) -> String {
        if text == "{}" { return text }
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              JSONSerialization.isValidJSONObject(json),
              let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return text }
        return String(decoding: data, as: UTF8.self)
    }

    private static func scan(_ db: Database, visit: (Asset, Version) throws -> Void) throws {
        let roots = try SourceRoot.fetchAll(db)
        let grants = Dictionary(uniqueKeysWithValues: roots.filter { $0.managementMode == .reference }.map {
            ($0.id, Self.access($0))
        })
        let hasLR = try db.tableExists("lightroom_edits")
        let cursor = try Asset.fetchCursor(db, sql: "SELECT * FROM assets ORDER BY id")
        // Timestamps, generated IDs and localized import labels do not distinguish edits.
        // Unknown JSON fields and the redo tail do. Never decode via the repair path.
        while let asset = try cursor.next() {
            let history = try String.fetchAll(db, sql: "SELECT develop_json FROM asset_history WHERE asset_id=? ORDER BY seq", arguments: [asset.id])
            let annotation = try Row.fetchOne(db, sql: "SELECT * FROM capture_annotations WHERE asset_id=?", arguments: [asset.id])
            let lr = hasLR ? try Row.fetchOne(db, sql: "SELECT settings,copy_name FROM lightroom_edits WHERE asset_id=?", arguments: [asset.id]) : nil
            let fields = [normalized(asset.developJson), String(asset.historyEnd), String(asset.rating),
                          asset.flag ?? "", asset.colorLabel ?? "", annotation?.dropFirst().map { $0.1.description }.description ?? "",
                          try lr?.decode(String?.self, forColumn: "settings") ?? "", try lr?.decode(String?.self, forColumn: "copy_name") ?? ""] + history.map(normalized)
            let digest = LibraryLayout.digest(fields.map { String($0.utf8.count) + ":" + $0 }.joined())
            // Pending hashes have a separate prefix and identify a known Lightroom
            // path only. They never match a verified SHA-256 by filename.
            let identity = asset.deleted ? "deleted-" + asset.contentHash : asset.contentHash
            let unavailable = grants[asset.sourceRootId].map {
                !FileManager.default.isReadableFile(atPath: $0.url.appendingPathComponent(asset.relPath).path)
            } ?? asset.missing
            try visit(asset, Version(hash: identity, edit: digest, unavailable: unavailable))
        }
    }

    /// Stage next to the result so publication is a single rename even across volumes.
    /// Both conversion and merge refuse to replace an unrelated file or existing package.
    public static func publish(at url: URL, build: (URL) throws -> Void) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path) else { throw CatalogError.packageExists(url) }
        let folder = url.deletingLastPathComponent().appendingPathComponent(".photons-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let stage = folder.appendingPathComponent(url.lastPathComponent)
        try build(stage)
        try fm.moveItem(at: stage, to: url)
    }

    @discardableResult
    public func commit(to url: URL, current: Catalog? = nil, progress: Progress = { _, _ in }) throws -> URL? {
        let destination = Self.canonical(url)
        let grant = FileAccessStore.shared.access(to: url)
        defer { withExtendedLifetime(grant) {} }
        try progress(0, addedCount)
        if let replacing {
            guard destination == replacing,
                  current.map({ Self.canonical($0.layout.packageURL) == replacing }) ?? true else { throw Self.invalid }
            let target = try current ?? Catalog.open(at: grant.url)
            let backups = target.layout.backupsURL
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            let file = backups.appendingPathComponent("before-merge-" + UUID().uuidString + ".db")
            let backup = try DatabaseQueue(path: file.path)
            try target.dbQueue.backup(to: backup)
            try backup.close()
            try apply(to: target, progress: progress)
            return file
        }
        guard current == nil else { throw Self.invalid }
        try Self.publish(at: grant.url) { stage in
            let target = try Catalog.create(at: stage)
            try apply(to: target, progress: progress)
            try target.dbQueue.close()
        }
        return nil
    }


    private static func access(_ root: SourceRoot) -> FileAccess {
        if let bookmark = root.bookmark, let resolved = try? FileAccessStore.resolve(bookmark) { return resolved.access }
        return FileAccessStore.shared.access(to: URL(fileURLWithPath: root.pathHint, isDirectory: true))
    }

    private func apply(to target: Catalog, progress: Progress) throws {
        let fm = FileManager.default
        var processed = 0
        var created: [URL] = []
        var committed = false
        defer { if !committed { for url in created { try? fm.removeItem(at: url) } } }
        var newRoots: [SourceRoot] = []
        try target.dbQueue.write { db in
            if replacing != nil {
                var remaining = baseline
                try Self.scan(db) { asset, version in
                    guard remaining.removeValue(forKey: asset.id) == version else {
                        throw CatalogError.fileOperationFailed(L10n.tr("libraryTransfer.changed"))
                    }
                }
                guard remaining.isEmpty else { throw CatalogError.fileOperationFailed(L10n.tr("libraryTransfer.changed")) }
            }
            var roots = try SourceRoot.fetchAll(db)
            for input in inputs.dropFirst(replacing == nil ? 0 : 1) {
                try progress(processed, addedCount)
                try input.queue.read { source in
                    let layout = LibraryLayout(packageURL: input.access.url)
                    var rootMap: [String: String] = [:], managed = Set<String>()
                    for var root in try SourceRoot.fetchAll(source) {
                        let old = root.id
                        if root.managementMode == .copy { managed.insert(old) }
                        else {
                            let grant = Self.access(root)
                            root.pathHint = grant.url.standardizedFileURL.path
                            root.bookmark = (try? FileAccessStore.bookmark(for: grant.url)) ?? root.bookmark
                        }
                        if let hit = roots.first(where: { $0.managementMode == root.managementMode && $0.pathHint == root.pathHint }) {
                            rootMap[old] = hit.id
                            if hit.managementMode == .reference, hit.bookmark == nil, let token = root.bookmark {
                                var upgraded = hit
                                upgraded.bookmark = token
                                try upgraded.update(db)
                                newRoots.append(upgraded)
                            }
                        } else {
                            root.id = UUID().uuidString
                            try root.insert(db)
                            roots.append(root)
                            newRoots.append(root)
                            rootMap[old] = root.id
                        }
                    }
                    let prefix = "merge-" + UUID().uuidString
                    let folder = target.layout.originalsURL.appendingPathComponent(prefix)
                    let hasLR = try source.tableExists("lightroom_edits")
                    if hasLR { try db.execute(sql: LightroomMigration.editsTable) }
                    var stacks: [String: [String]] = [:], copied = Set<String>()
                    let rows = try Asset.fetchCursor(source, sql: "SELECT * FROM assets ORDER BY stack_id, stack_rank, id")
                    while var photo = try rows.next() {
                        let old = photo.id
                        guard let id = input.ids[old], let root = rootMap[photo.sourceRootId] else { throw Self.invalid }
                        if let stack = photo.stackId { stacks[stack, default: []].append(id) }
                        guard input.added.contains(old) else { continue }
                        let relative = photo.relPath
                        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\0"),
                              !relative.split(separator: "/").contains("..") else { throw Self.invalid }
                        if managed.contains(photo.sourceRootId) {
                            if copied.isEmpty {
                                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                                created.append(folder)
                            }
                            if copied.insert(relative).inserted {
                                let original = layout.originalsURL.appendingPathComponent(relative)
                                let resolved = original.resolvingSymlinksInPath()
                                let base = layout.originalsURL.resolvingSymlinksInPath()
                                guard Catalog.path(base.path, contains: resolved.path),
                                      resolved.path == base.appendingPathComponent(relative).standardizedFileURL.path,
                                      (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                                    throw CatalogError.fileOperationFailed(L10n.tr("libraryTransfer.unsafePath"))
                                }
                                let dest = folder.appendingPathComponent(relative)
                                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                                try fm.copyItem(at: original, to: dest)
                                guard try FileHasher.sha256(of: dest) == photo.contentHash else {
                                    throw CatalogError.fileOperationFailed(L10n.tr("libraryTransfer.changed"))
                                }
                            }
                            photo.relPath = prefix + "/" + relative
                        }
                        photo.id = id
                        photo.sourceRootId = root
                        photo.stackRank = 0
                        photo.stackId = nil
                        try photo.insert(db)
                        try Self.copyDetails(old, id, from: source, into: db, hasLR: hasLR)
                        processed += 1
                        try progress(processed, addedCount)
                    }
                    for ids in stacks.values where ids.count > 1 {
                        let stackID = UUID().uuidString
                        var rank = 0
                        for id in ids {
                            try db.execute(sql: "UPDATE assets SET stack_id=?,stack_rank=? WHERE id=? AND stack_id IS NULL",
                                           arguments: [stackID, rank, id])
                            rank += db.changesCount
                        }
                        if rank == 1 {
                            try db.execute(sql: "UPDATE assets SET stack_id=NULL WHERE stack_id=?", arguments: [stackID])
                        }
                    }
                    try MergeCollections.copy(from: source, into: db, assets: input.ids, roots: rootMap)
                }
            }
            if !conflicts.isEmpty {
                let base = L10n.tr("libraryTransfer.versions")
                var name = base, suffix = 2
                while try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM albums WHERE name=? COLLATE NOCASE)", arguments: [name]) == true {
                    name = "\(base) (\(suffix))"
                    suffix += 1
                }
                let album = Album(id: Self.albumPrefix + UUID().uuidString, name: name)
                try album.insert(db)
                for (position, id) in conflicts.enumerated() {
                    try db.execute(sql: "INSERT INTO album_assets VALUES(?,?,?)", arguments: [album.id, id, position])
                }
                conflictAlbumName = name
            }
            guard try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil else { throw Self.invalid }
            try progress(addedCount, addedCount)
        }
        committed = true
        for root in newRoots { target.retainSourceAccess(root) }
    }

    static let albumPrefix = "merged-edits-"

    private static func copyDetails(_ old: String, _ id: String, from source: Database,
                                    into db: Database, hasLR: Bool) throws {
        if var meta = try AssetMetadata.fetchOne(source, key: old) {
            meta.assetId = id
            try meta.insert(db)
        }
        let history = try AssetHistory.fetchCursor(source, sql: "SELECT * FROM asset_history WHERE asset_id=?", arguments: [old])
        while var step = try history.next() {
            step.assetId = id
            try step.insert(db)
        }
        // Both queues have the same schema. Keep opaque payloads verbatim.
        var tables = [("capture_annotations", "body_id,body_name,lens_id,lens_name,shift_x_mm,shift_y_mm,tilt_deg,swing_deg,shift_x_solved,shift_y_solved"),
                      ("develop_quarantine", "develop_json,develop_version,reason,quarantined_at")]
        if hasLR { tables.append(("lightroom_edits", "settings,copy_name")) }
        for (table, columns) in tables {
            let rows = try Row.fetchCursor(source, sql: "SELECT \(columns) FROM \(table) WHERE asset_id=?", arguments: [old])
            while let row = try rows.next() {
                let values = [id.databaseValue] + row.databaseValues
                let placeholders = Array(repeating: "?", count: values.count).joined(separator: ",")
                try db.execute(sql: "INSERT INTO \(table) (asset_id,\(columns)) VALUES (\(placeholders))",
                               arguments: StatementArguments(values))
            }
        }
    }
}
