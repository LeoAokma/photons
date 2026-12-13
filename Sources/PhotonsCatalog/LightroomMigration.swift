import Foundation
import GRDB
import PhotonsCore
import PhotonsFileAccess
import PhotonsLocalization

/// A conversion produces an isolated native package. The caller chooses its final
/// location (or merges it into a live catalog) only after conversion succeeds.
public enum LightroomMigration {
    public struct Summary: Sendable {
        public fileprivate(set) var imported = 0
        public fileprivate(set) var unavailable = 0
        public fileprivate(set) var skipped = 0
        public fileprivate(set) var stacks = 0
        public fileprivate(set) var adjusted = 0
    }

    static let pendingHash = "lr-pending-"
    static let editsTable = """
        CREATE TABLE IF NOT EXISTS lightroom_edits (
            asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
            settings TEXT, copy_name TEXT
        )
        """
    private static var invalid: CatalogError { .fileOperationFailed(L10n.tr("libraryTransfer.invalid")) }

    private static func auxiliary(_ url: URL) -> Bool {
        url.pathComponents.contains {
            let name = $0.lowercased()
            return name.hasSuffix(".lrdata") || name.hasSuffix(".lrcat-data") || name.hasSuffix(".lrprev")
        }
    }

    public static func accepts(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "lrcat" && !auxiliary(url) && !auxiliary(url.resolvingSymlinksInPath())
    }

    public static func convert(_ source: URL, to destination: URL, includeAdjustments: Bool = true,
                               progress: (Int, Int) throws -> Void = { _, _ in }) throws -> Summary {
        let fm = FileManager.default
        let grant = FileAccessStore.shared.access(to: source)
        defer { withExtendedLifetime(grant) {} }
        let file = grant.url
        func closed() -> Bool {
            !fm.fileExists(atPath: file.path + ".lock") &&
            ["-wal", "-journal"].allSatisfy {
                ((try? fm.attributesOfItem(atPath: file.path + $0)[.size] as? NSNumber)?.int64Value ?? 0) == 0
            }
        }
        guard accepts(file), closed(),
              try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
              (try file.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw invalid }
        // SQLite can create -shm even for a readonly connection. Open a private clone
        // of the closed main file, never a Lightroom preview package or its sidecars.
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        let clone = scratch.appendingPathComponent("catalog.sqlite")
        let before = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        try fm.copyItem(at: file, to: clone)
        let after = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard closed(), before.contentModificationDate == after.contentModificationDate,
              before.fileSize == after.fileSize else { throw invalid }
        var config = Configuration()
        // A closed WAL catalog may have no -shm. Let SQLite initialize it only
        // in scratch, then restrict all queries, including schema inspection.
        config.prepareDatabase { try $0.execute(sql: "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON") }
        let input = try DatabaseQueue(path: clone.path, configuration: config)
        guard !fm.fileExists(atPath: destination.path) else { throw CatalogError.packageExists(destination) }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        var complete = false
        defer { if !complete { try? fm.removeItem(at: destination) } }
        let output = try Catalog.create(at: destination)
        let summary = try input.read { lr in
            try output.dbQueue.write { db in
                try read(lr, into: db, includeAdjustments: includeAdjustments, progress: progress)
            }
        }
        try output.dbQueue.close()
        complete = true
        return summary
    }

    private struct Original {
        let hash: String
        let size: Int
        let mtime: Double
        let meta: PhotoMetadata?
        var unavailable: Bool { hash.hasPrefix(pendingHash) }

        init(_ file: URL) throws {
            let attrs = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            size = attrs?.fileSize ?? 0
            mtime = attrs?.contentModificationDate?.timeIntervalSince1970 ?? 0
            guard attrs?.isRegularFile == true, FileManager.default.isReadableFile(atPath: file.path) else {
                hash = pendingHash + LibraryLayout.digest(file.standardizedFileURL.path)
                meta = nil
                return
            }
            hash = try FileHasher.sha256(of: file)
            meta = try? MetadataReader.read(file)
        }
    }

    private static func read(_ lr: Database, into db: Database, includeAdjustments: Bool, progress: (Int, Int) throws -> Void) throws -> Summary {
        let tables = Set(try String.fetchAll(lr, sql: "SELECT name FROM sqlite_master WHERE type='table'"))
        guard tables.isSuperset(of: ["Adobe_images", "AgLibraryFile", "AgLibraryFolder", "AgLibraryRootFolder"]) else {
            throw invalid
        }
        let imageColumns = Set(try lr.columns(in: "Adobe_images").map(\.name))
        let columns = ["rating", "pick", "colorLabels", "captureTime", "fileWidth", "fileHeight", "copyName"].map {
            imageColumns.contains($0) ? "i.\($0)" : "NULL AS \($0)"
        }.joined(separator: ", ")
        let filenames = Set(try lr.columns(in: "AgLibraryFile").map(\.name))
        let name = filenames.contains("idx_filename") ? "f.idx_filename" : "f.baseName || '.' || f.extension"
        let hasEdits = includeAdjustments && tables.contains("Adobe_imageDevelopSettings")
        let total = try Int.fetchOne(lr, sql: "SELECT count(*) FROM Adobe_images") ?? 0
        try progress(0, total)
        let rows = try Row.fetchCursor(lr, sql: """
            SELECT i.id_local AS imageID, \(columns), \(name) AS filename, d.pathFromRoot, r.absolutePath,
                   \(hasEdits ? "e.text" : "NULL") AS settings
            FROM Adobe_images i
            LEFT JOIN AgLibraryFile f ON f.id_local=i.rootFile
            LEFT JOIN AgLibraryFolder d ON d.id_local=f.folder
            LEFT JOIN AgLibraryRootFolder r ON r.id_local=d.rootFolder
            \(hasEdits ? "LEFT JOIN Adobe_imageDevelopSettings e ON e.image=i.id_local" : "")
            ORDER BY i.rootFile, i.id_local
            """)
        try db.execute(sql: editsTable)
        var summary = Summary(), roots: [String: SourceRoot] = [:], mapping: [Int64: String] = [:]
        var grants: [FileAccess] = []
        defer { withExtendedLifetime(grants) {} }
        var previous: (URL, Original)?
        let time = ISO8601.now()
        while let row = try rows.next() {
            let id: Int64? = try row.decode(forColumn: "imageID")
            let dir = (try row.decode(String?.self, forColumn: "pathFromRoot") ?? "").replacingOccurrences(of: "\\", with: "/")
            guard let id, let absolute = try row.decode(String?.self, forColumn: "absolutePath"), absolute.hasPrefix("/"),
                  let filename = try row.decode(String?.self, forColumn: "filename"), !filename.contains("/"), !filename.contains("\\"),
                  !dir.hasPrefix("/"), !dir.split(separator: "/").contains(".."),
                  ![absolute, dir, filename].contains(where: { $0.contains("\0") }),
                  let kind = AssetKind.detect((filename as NSString).pathExtension) else {
                summary.skipped += 1
                try progress(summary.imported + summary.skipped, total)
                continue
            }
            let rootURL = URL(fileURLWithPath: absolute, isDirectory: true).standardizedFileURL
            let relative = (dir.split(separator: "/").filter { $0 != "." }.map(String.init) + [filename]).joined(separator: "/")
            let file = rootURL.appendingPathComponent(relative)
            guard !auxiliary(file), !auxiliary(file.resolvingSymlinksInPath()) else {
                summary.skipped += 1
                try progress(summary.imported + summary.skipped, total)
                continue
            }
            let root: SourceRoot
            if let existing = roots[rootURL.path] { root = existing }
            else {
                let grant = FileAccessStore.shared.access(to: rootURL)
                grants.append(grant)
                root = SourceRoot(bookmark: try? FileAccessStore.bookmark(for: rootURL),
                                  displayName: rootURL.lastPathComponent, pathHint: rootURL.path, managementMode: .reference,
                                  status: FileManager.default.isReadableFile(atPath: rootURL.path) ? .online : .offline)
                try root.insert(db)
                roots[rootURL.path] = root
            }
            let original: Original
            if let previous, previous.0 == file { original = previous.1 }
            else { original = try autoreleasepool { try Original(file) } }
            previous = (file, original)
            let meta = original.meta
            let pick = (try row.decode(Double?.self, forColumn: "pick")) ?? 0
            let rating = (try row.decode(Double?.self, forColumn: "rating")) ?? 0
            let capture: String? = try row.decode(String?.self, forColumn: "captureTime")
            let label = (try row.decode(String?.self, forColumn: "colorLabels") ?? "").lowercased()
            let colors = ["红":"red","黄":"yellow","绿":"green","蓝":"blue","紫":"purple","橙":"orange"]
            let color = colors[label.replacingOccurrences(of: "色", with: "")] ?? label
            let settings: String? = try row.decode(String?.self, forColumn: "settings"), copy: String? = try row.decode(String?.self, forColumn: "copyName")
            let edit = settings.map(LightroomAdjustments.convert) ?? .neutral
            let adjusted = edit != .neutral
            let asset = Asset(sourceRootId: root.id, relPath: relative, filename: filename,
                ext: file.pathExtension.lowercased(), kind: kind, size: original.size, mtime: original.mtime,
                contentHash: original.hash, width: try meta?.width ?? row.decode(Int?.self, forColumn: "fileWidth"), height: try meta?.height ?? row.decode(Int?.self, forColumn: "fileHeight"),
                captureTime: meta?.captureTime ?? capture, captureLocalDate: capture.map { String($0.prefix(10)) } ?? meta?.captureLocalDate,
                captureTimeSource: meta?.captureTimeSource ?? "lightroom", rating: Int(max(0, min(rating, 5))),
                flag: pick > 0 ? "pick" : (pick < 0 ? "reject" : nil), colorLabel: color.isEmpty ? nil : color,
                cameraMake: meta?.cameraMake, cameraModel: meta?.cameraModel, cameraKey: meta?.cameraKey, lens: meta?.lens,
                developJson: adjusted ? try Catalog.encode(edit) : "{}", developVersion: adjusted ? 2 : 1,
                editTime: adjusted ? time : nil, historyEnd: adjusted ? 2 : 0, importedAt: time, missing: original.unavailable)
            try asset.insert(db)
            try AssetMetadata(assetId: asset.id, exifJson: meta?.exifJSON ?? "{}", xmpBlob: meta?.xmpBlob,
                              iso: meta?.iso, focalLength: meta?.focalLength, aperture: meta?.aperture,
                              shutter: meta?.shutter, orientation: meta?.orientation,
                              isPhotonsPanorama: meta?.isPhotonsPanorama ?? false).insert(db)
            try AssetHistory(assetId: asset.id, seq: 1, developJson: "{}", label: "import", createdAt: time).insert(db)
            if adjusted {
                summary.adjusted += 1
                try AssetHistory(assetId: asset.id, seq: 2, developJson: asset.developJson,
                                 label: "Lightroom", createdAt: time).insert(db)
            }
            if settings != nil || copy != nil {
                try db.execute(sql: "INSERT INTO lightroom_edits VALUES (?,?,?)", arguments: [asset.id, settings, copy])
            }
            mapping[id] = asset.id
            summary.imported += 1
            if original.unavailable { summary.unavailable += 1 }
            try progress(summary.imported + summary.skipped, total)
        }
        guard summary.imported > 0 else { throw CatalogError.fileOperationFailed(L10n.tr("libraryTransfer.empty")) }
        summary.stacks = try organization(lr, db, tables, mapping)
        return summary
    }

    private static func organization(_ lr: Database, _ db: Database, _ tables: Set<String>,
                                     _ assets: [Int64: String]) throws -> Int {
        var stacks = 0
        if tables.contains("AgLibraryFolderStackImage") {
            let cursor = try Row.fetchCursor(lr, sql: "SELECT stack,image FROM AgLibraryFolderStackImage ORDER BY stack,position")
            var previous: Int64?, members: [String] = []
            func save() throws {
                guard members.count > 1 else { return }
                let uuid = UUID().uuidString
                for (rank, id) in members.enumerated() {
                    try db.execute(sql: "UPDATE assets SET stack_id=?, stack_rank=? WHERE id=?", arguments: [uuid, rank, id])
                }
                stacks += 1
            }
            while let row = try cursor.next() {
                let stack: Int64 = try row.decode(Int64.self, forColumn: "stack")
                if previous != stack { try save(); previous = stack; members = [] }
                if let asset = assets[try row.decode(Int64.self, forColumn: "image")] { members.append(asset) }
            }
            try save()
        }
        if tables.isSuperset(of: ["AgLibraryKeyword", "AgLibraryKeywordImage"]) {
            let cursor = try Row.fetchCursor(lr, sql: """
                SELECT ki.image, k.name FROM AgLibraryKeywordImage ki
                JOIN AgLibraryKeyword k ON k.id_local=ki.tag WHERE k.name IS NOT NULL AND k.name!=''
                """)
            while let row = try cursor.next() {
                guard let asset = assets[try row.decode(Int64.self, forColumn: "image")] else { continue }
                let name = try row.decode(String.self, forColumn: "name")
                try db.execute(sql: "INSERT OR IGNORE INTO keywords(id,name) VALUES(?,?)", arguments: [UUID().uuidString, name])
                try db.execute(sql: "INSERT OR IGNORE INTO photo_keywords SELECT ?,id FROM keywords WHERE name=?", arguments: [asset, name])
            }
        }
        if tables.isSuperset(of: ["AgLibraryCollection", "AgLibraryCollectionImage"]) {
            var albums: [Int64: String] = [:]
            let list = try Row.fetchAll(lr, sql: "SELECT id_local, name, parent, creationId FROM AgLibraryCollection WHERE coalesce(systemOnly,0)=0")
            var parents: [Int64: Int64] = [:]
            for row in list where (try row.decode(String?.self, forColumn: "creationId")) == "com.adobe.ag.library.collection" {
                let id: Int64 = try row.decode(Int64.self, forColumn: "id_local")
                albums[id] = UUID().uuidString
            }
            // Only keep groups with static children. Smart collection rules cannot be
            // evaluated by Photons and would otherwise look like empty user albums.
            for row in list { parents[try row.decode(Int64.self, forColumn: "id_local")] = try row.decode(Int64?.self, forColumn: "parent") }
            for child in Array(albums.keys) {
                var seen: Set<Int64> = [child]
                var next = parents[child]
                while let id = next {
                    guard seen.insert(id).inserted else { throw invalid }
                    if albums[id] == nil { albums[id] = UUID().uuidString }
                    next = parents[id]
                }
            }
            for row in list {
                let id: Int64 = try row.decode(Int64.self, forColumn: "id_local")
                if let uuid = albums[id], let name = try row.decode(String?.self, forColumn: "name") {
                    try Album(id: uuid, name: name).insert(db)
                }
            }
            for (id, parent) in parents {
                if let child = albums[id], let group = albums[parent] {
                    try db.execute(sql: "UPDATE albums SET parent_id=? WHERE id=?", arguments: [group, child])
                }
            }
            let rows = try Row.fetchCursor(lr, sql: "SELECT collection,image FROM AgLibraryCollectionImage ORDER BY collection,positionInCollection")
            var position = 0
            while let row = try rows.next() {
                if let album = albums[try row.decode(Int64.self, forColumn: "collection")], let asset = assets[try row.decode(Int64.self, forColumn: "image")] {
                    try db.execute(sql: "INSERT OR IGNORE INTO album_assets VALUES(?,?,?)", arguments: [album, asset, position])
                    position += 1
                }
            }
        }
        return stacks
    }
}
