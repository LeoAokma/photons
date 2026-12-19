import Foundation
import GRDB
import PhotonsFileAccess
import PhotonsLocalization

public enum SourceConnectionError: LocalizedError, Equatable {
    case unavailable, differentVolume

    public var errorDescription: String? {
        switch self {
        case .unavailable: return L10n.tr("source.unavailable")
        case .differentVolume: return L10n.tr("source.differentVolume")
        }
    }
}

extension SourceRoot {
    func requireOriginals() throws {
        if managementMode == .reference && status == .offline { throw SourceConnectionError.unavailable }
    }
}

extension Catalog {
    /// Called on open and on explicit reconnect. FileAccessStore resolves without
    /// mounting a disk or showing a permission dialog. Never discard a failed grant.
    func restoreSourceAccess() throws {
        for root in try roots() where root.managementMode == .reference {
            do { _ = try restoreConnection(root) }
            catch is SourceConnectionError { try markOffline(root) }
        }
    }

    static func checkVolume(of url: URL, against root: SourceRoot) throws {
        guard let expected = root.volumeUuid, !expected.isEmpty else { return }
        guard let actual = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        else { throw SourceConnectionError.unavailable }
        guard actual.caseInsensitiveCompare(expected) == .orderedSame
        else { throw SourceConnectionError.differentVolume }
    }

    private func checkDirectory(_ folder: URL, for root: SourceRoot) throws {
        let fm = FileManager.default
        var directory: ObjCBool = false
        if fm.fileExists(atPath: folder.path, isDirectory: &directory), directory.boolValue,
           fm.isReadableFile(atPath: folder.path) {
            try Self.checkVolume(of: folder, against: root)
            return
        }
        #if os(macOS)
        // Individually selected files may be readable even when their parent
        // directory is outside the sandbox grant. Check the resolved file too.
        for url in FileAccessStore.shared.rememberedURLs()
        where AssetKind.detect(url.pathExtension) != nil && Self.path(root.pathHint, contains: url.path) {
            let access = FileAccessStore.shared.access(to: url)
            defer { withExtendedLifetime(access) {} }
            if Self.path(folder.path, contains: access.url.path), fm.isReadableFile(atPath: access.url.path) {
                try Self.checkVolume(of: access.url, against: root)
                return
            }
        }
        #endif
        throw SourceConnectionError.unavailable
    }

    /// A disk may return at "/Volumes/Name 1". File-only imports lack a folder
    /// bookmark, but have a volume UUID and a path relative to the mount point.
    private func originalFolder(_ root: SourceRoot) -> URL {
        let stored = URL(fileURLWithPath: root.pathHint, isDirectory: true)
        #if os(macOS)
        let components = stored.pathComponents
        if components.count >= 3, components[1] == "Volumes", let uuid = root.volumeUuid,
           let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey]),
           let volume = volumes.first(where: {
               (try? $0.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)?.lowercased() == uuid.lowercased()
           }) {
            return components.dropFirst(3).reduce(volume) { $0.appendingPathComponent($1, isDirectory: true) }
        }
        #endif
        return stored
    }

    private func restoreConnection(_ root: SourceRoot) throws -> SourceRoot {
        let resolved = root.bookmark.flatMap { try? FileAccessStore.resolve($0) }
        let access = resolved?.access ?? FileAccessStore.shared.access(to: originalFolder(root))
        let folder = access.url.standardizedFileURL
        try checkDirectory(folder, for: root)
        var updated = root
        updated.status = .online
        updated.pathHint = folder.path
        if updated.pathHint != root.pathHint || resolved?.stale == true {
            updated.bookmark = (try? FileAccessStore.bookmark(for: access.url)) ?? root.bookmark
        }
        if updated != root {
            let record = updated
            try dbQueue.write { db in try record.update(db) }
        }
        sourceAccessLock.withLock { sourceAccess[root.id] = access }
        if let token = updated.bookmark, resolved != nil || updated.bookmark != root.bookmark {
            FileAccessStore.shared.rememberBookmark(token, for: access.url)
        }
        return updated
    }

    private func markOffline(_ root: SourceRoot) throws {
        if root.status != .offline {
            try dbQueue.write { db in
                try db.execute(sql: "UPDATE source_roots SET status='offline' WHERE id=?", arguments: [root.id])
            }
        }
        sourceAccessLock.withLock {
            sourceAccess.removeValue(forKey: root.id)
            sourceAccess = sourceAccess.filter { key, _ in
                !key.hasPrefix("file:") || !Self.path(root.pathHint, contains: String(key.dropFirst(5)))
            }
        }
    }

    /// A didUnmount event names the old mount point, which no longer exists.
    /// Match paths by component, without touching the disk or scanning assets.
    public func volumeDidUnmount(at volume: URL) throws {
        try sourceConnectionLock.withLock {
            for root in try roots() where root.managementMode == .reference
                && Self.path(volume.standardizedFileURL.path, contains: root.pathHint) {
                try markOffline(root)
            }
        }
    }

    @discardableResult
    public func reconnectSourceRoot(id: String) throws -> SourceRoot {
        try sourceConnectionLock.withLock {
            guard let root = try root(id: id) else { throw CatalogError.noSuchSourceRoot(id) }
            guard root.managementMode == .reference else { return root }
            do { return try restoreConnection(root) }
            catch let error as SourceConnectionError {
                try markOffline(root)
                throw error
            }
        }
    }

    /// Passive checks (wake, returning to the app) detect lost connections only.
    /// Opening or explicitly rescanning a library can also restore offline roots.
    @discardableResult
    public func refreshRootStatus(reconnectOffline: Bool = true) throws -> [SourceRoot] {
        try sourceConnectionLock.withLock {
            for root in try roots() {
                if root.managementMode == .copy {
                    if root.status == .offline {
                        try dbQueue.write { db in
                            try db.execute(sql: "UPDATE source_roots SET status='online' WHERE id=?", arguments: [root.id])
                        }
                    }
                    continue
                }
                do {
                    if root.status == .online {
                        try checkDirectory(URL(fileURLWithPath: root.pathHint, isDirectory: true), for: root)
                    } else if reconnectOffline {
                        _ = try restoreConnection(root)
                    }
                } catch is SourceConnectionError { try markOffline(root) }
            }
            return try roots()
        }
    }
}
