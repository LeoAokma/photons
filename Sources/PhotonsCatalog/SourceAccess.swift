import Foundation
import GRDB
import PhotonsFileAccess

extension Catalog {
    func retainSourceAccess(_ root: SourceRoot) {
        guard root.managementMode == .reference else { return }
        let access = root.bookmark.flatMap { try? FileAccessStore.resolve($0).access }
            ?? FileAccessStore.shared.access(to: URL(fileURLWithPath: root.pathHint))
        sourceAccessLock.lock()
        sourceAccess[root.id] = access
        sourceAccessLock.unlock()
        if let bookmark = root.bookmark { FileAccessStore.shared.rememberBookmark(bookmark, for: access.url) }
    }

    /// Scans hold the grant for one file. A URL returned to a lazy decoder needs the
    /// grant to stay alive after the caller returns, until the catalog closes.
    func fileGrant(for url: URL, in root: SourceRoot, retain: Bool = false) -> FileAccess? {
        #if os(macOS)
        guard root.managementMode == .reference,
              root.bookmark == nil || !FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        guard retain else { return FileAccessStore.shared.access(to: url) }
        let key = "file:" + url.standardizedFileURL.path
        return sourceAccessLock.withLock {
            if let hit = sourceAccess[key], FileManager.default.isReadableFile(atPath: hit.url.path) { return hit }
            let access = FileAccessStore.shared.access(to: url)
            if FileManager.default.isReadableFile(atPath: access.url.path) { sourceAccess[key] = access }
            return access
        }
        #else
        return nil
        #endif
    }

    func sourceURL(for root: SourceRoot) -> URL {
        sourceAccessLock.lock(); defer { sourceAccessLock.unlock() }
        return sourceAccess[root.id]?.url ?? URL(fileURLWithPath: root.pathHint, isDirectory: true)
    }

    /// Explicit folder reselection upgrades a pre-sandbox library without reimporting its photos.
    public func authorizeSourceFolder(_ folder: URL) throws {
        try FileAccessStore.shared.rememberSelection(folder)
        let access = FileAccessStore.shared.access(to: folder)
        defer { withExtendedLifetime(access) {} }
        let path = access.url.standardizedFileURL.path
        for var root in try roots() where root.managementMode == .reference && Self.path(path, contains: root.pathHint) {
            try Self.checkVolume(of: URL(fileURLWithPath: root.pathHint), against: root)
            root.bookmark = try FileAccessStore.bookmark(for: URL(fileURLWithPath: root.pathHint))
            let updated = root
            try dbQueue.write { db in try updated.update(db) }
            retainSourceAccess(root)
        }
    }
}
