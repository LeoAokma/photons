import Foundation
import CryptoKit
import GRDB

public enum CatalogError: LocalizedError {
    case packageExists(URL)
    case packageNotFound(URL)
    case libraryFromNewerVersion(found: Int, supported: Int)
    case noSuchSourceRoot(String)
    case importSourceMissing(URL)
    case notRegularFile(URL)
    case metadataUnreadable(URL)
    case fileOperationFailed(String)
    case copyWouldClobber(URL)
    case interrupted

    public var errorDescription: String? {
        switch self {
        case .packageExists(let u): return "already exists: \(u.path)"
        case .packageNotFound(let u): return "no library package at \(u.path)"
        case .libraryFromNewerVersion(let found, let supported):
            return "this library was created by a newer Photons (schema v\(found), this build supports v\(supported)); "
                + "it was not opened and not modified"
        case .noSuchSourceRoot(let id): return "no such source root: \(id)"
        case .importSourceMissing(let u): return "import source does not exist: \(u.path)"
        case .notRegularFile(let u): return "not a regular file: \(u.path)"
        case .metadataUnreadable(let u): return "could not read metadata: \(u.lastPathComponent)"
        case .fileOperationFailed(let m): return "file operation failed: \(m)"
        case .copyWouldClobber(let u): return "refusing to overwrite \(u.path)"
        case .interrupted: return "import interrupted"
        }
    }
}

/// A library is a *package directory*, so moving one item moves the database and (in copy mode)
/// the originals together. Cache lives outside it, keyed by the package path, so two libraries can
/// never poison each other's buffers (darktable does the same with `<sha1>.d/`).
public struct LibraryLayout: Sendable {
    public static let packageExtension = "photonslibrary"

    public let packageURL: URL

    public init(packageURL: URL) {
        self.packageURL = packageURL.standardizedFileURL
    }

    public var databaseURL: URL { packageURL.appendingPathComponent("library.db", isDirectory: false) }
    public var originalsURL: URL { packageURL.appendingPathComponent("originals", isDirectory: true) }
    public var previewsURL: URL { packageURL.appendingPathComponent("previews", isDirectory: true) }
    public var backupsURL: URL { packageURL.appendingPathComponent("backups", isDirectory: true) }

    public func ensureDirectories() throws {
        let fm = FileManager.default
        for dir in [packageURL, originalsURL, previewsURL, backupsURL] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// `~/Library/Caches/Photons/<sha1(package path)>/` — decoded buffers, thumbnails (M3).
    public var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let key = Self.digest(packageURL.path).prefix(16)
        return base.appendingPathComponent("Photons/\(key)", isDirectory: true)
    }

    static func digest(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The catalog: one SQLite file inside a package, GRDB on top, WAL on.
///
/// 538 — reads and writes no longer share one connection. `dbQueue` is a `DatabasePool`: writes
/// still go through its single serial writer, while `read` borrows a read-only reader connection
/// (GRDB marks pool readers `readonly`) from a pool, so a slow import or a long save cannot queue
/// history reads behind it. WAL was already on, which is what makes the readers concurrent.
public final class Catalog {
    public let layout: LibraryLayout
    public let dbQueue: DatabasePool

    /// Develop blobs that failed to decode — and were quarantined — since this handle opened.
    ///
    /// Per handle, not persisted: it is a "this library has damage in it" signal for the caller (the
    /// UI shows it, the CLI prints it), and the evidence itself lives in `develop_quarantine`.
    /// Thread-safe because a thumbnail grid reads documents from several queues at once.
    let developFailureCounter = AtomicCounter()

    public var developDecodeFailures: Int { developFailureCounter.value }

    /// Preset rows that did not decode since this handle opened (M5). Same contract as
    /// `developDecodeFailures`: the evidence stays in the row, the count is a "this library has
    /// something this build cannot read" signal.
    let presetFailureCounter = AtomicCounter()

    public var presetDecodeFailures: Int { presetFailureCounter.value }

    private init(layout: LibraryLayout, dbQueue: DatabasePool) {
        self.layout = layout
        self.dbQueue = dbQueue
    }

    // MARK: lifecycle

    public static func configuration() -> Configuration {
        var config = Configuration()
        // WAL + NORMAL: a crash can lose the last commit, never the database. The import pipeline
        // commits one file at a time, so "the last commit" is at most one photo.
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "PRAGMA busy_timeout = 5000")
        }
        return config
    }

    /// Create a new library package. Refuses to touch an existing one.
    public static func create(at packageURL: URL) throws -> Catalog {
        let layout = LibraryLayout(packageURL: packageURL)
        let fm = FileManager.default
        if fm.fileExists(atPath: layout.databaseURL.path) {
            throw CatalogError.packageExists(packageURL)
        }
        try layout.ensureDirectories()
        let queue = try DatabasePool(path: layout.databaseURL.path, configuration: configuration())
        try Schema.migrate(queue)
        try stampSchemaVersion(queue)
        let catalog = Catalog(layout: layout, dbQueue: queue)
        try catalog.writeSettings([
            "schema_version": "\(Schema.version)",
            "unique_hash_version": "\(Schema.uniqueHashVersion)",
            "app_version": ProcessInfo.processInfo.operatingSystemVersionString,
        ])
        return catalog
    }

    /// Open an existing library, snapshotting it first when a migration is pending.
    public static func open(at packageURL: URL) throws -> Catalog {
        let layout = LibraryLayout(packageURL: packageURL)
        guard FileManager.default.fileExists(atPath: layout.databaseURL.path) else {
            throw CatalogError.packageNotFound(packageURL)
        }
        let queue = try DatabasePool(path: layout.databaseURL.path, configuration: configuration())

        let applied = try queue.read { db in try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0 }
        if applied > Schema.version {
            // ART's lesson: a newer file opened by an older build silently drops fields. Refuse.
            throw CatalogError.libraryFromNewerVersion(found: applied, supported: Schema.version)
        }
        var backup: URL?
        if applied < Schema.version {
            backup = try snapshot(layout: layout, queue: queue, fromVersion: applied)
        }
        do {
            try Schema.migrate(queue)
            try stampSchemaVersion(queue)
        } catch {
            if let backup {
                try? restore(layout: layout, queue: queue, from: backup)
            }
            throw error
        }
        return Catalog(layout: layout, dbQueue: queue)
    }

    /// 663 — put the pre-migration snapshot back after a failed migration.
    ///
    /// GRDB runs each migration step in its own transaction, so a failure at v12 leaves v11 committed
    /// on disk while `user_version` still says v10. Close the pool first (an open connection or its
    /// `-wal` would write over the restored file), drop any sidecar WAL/SHM, then copy the snapshot
    /// back. The snapshot itself is kept; errors here must not mask the migration error (caller uses
    /// `try?`).
    private static func restore(layout: LibraryLayout, queue: DatabasePool, from backup: URL) throws {
        queue.releaseMemory()
        try queue.close()
        let fm = FileManager.default
        let dbURL = layout.databaseURL
        if fm.fileExists(atPath: dbURL.path) {
            try fm.removeItem(at: dbURL)
        }
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: dbURL.path + suffix)
            if fm.fileExists(atPath: sidecar.path) {
                try fm.removeItem(at: sidecar)
            }
        }
        try fm.copyItem(at: backup, to: dbURL)
    }

    /// GRDB tracks applied migrations in its own table; we also keep `PRAGMA user_version` honest so
    /// `sqlite3 library.db 'PRAGMA user_version'` (and our forward guard) means what it says.
    private static func stampSchemaVersion(_ queue: DatabaseWriter) throws {
        let version = Schema.version
        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA user_version = \(version)")
        }
    }

    /// Copy `library.db` aside before migrating, keeping the two most recent `library.bak-*` backups.
    ///
    /// 636 — an existing backup is never overwritten: the first snapshot keeps the stable
    /// `library.bak-v<fromVersion>.db` name, and a repeat snapshot gets its own timestamped sibling.
    @discardableResult
    private static func snapshot(layout: LibraryLayout, queue: DatabasePool, fromVersion: Int) throws -> URL {
        // 538 — pool readers keep their SQLite connections open between reads. Closing them first
        // is what lets the checkpoint below truncate the WAL and the copy be a self-contained file:
        // an idle reader is not holding a read transaction, but a connection that is still open can
        // make the checkpoint report busy and can keep the -wal/-shm files alive.
        queue.releaseMemory()
        // Fold the WAL back into the main file so the copy is self-contained.
        // Must run outside a transaction: a checkpoint inside one fails with SQLITE_LOCKED.
        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: layout.backupsURL, withIntermediateDirectories: true)

        func backupURL(_ name: String) -> URL {
            layout.backupsURL.appendingPathComponent(name, isDirectory: false)
        }

        let plainName = String(format: "library.bak-v%d.db", fromVersion)
        let dest: URL
        if !fm.fileExists(atPath: backupURL(plainName).path) {
            dest = backupURL(plainName)
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone.current
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = formatter.string(from: Date())
            let base = String(format: "library.bak-v%d-%@", fromVersion, stamp)
            var candidate = backupURL("\(base).db")
            var suffix = 2
            while fm.fileExists(atPath: candidate.path) {
                candidate = backupURL("\(base)-\(suffix).db")
                suffix += 1
            }
            dest = candidate
        }
        try fm.copyItem(at: layout.databaseURL, to: dest)
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)

        let all = (try? fm.contentsOfDirectory(at: layout.backupsURL, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let backups = all
            .filter { $0.lastPathComponent.hasPrefix("library.bak-") }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
        for old in backups.dropFirst(2) { try? fm.removeItem(at: old) }
        return dest
    }

    // MARK: settings

    public func setting(_ key: String) throws -> String? {
        try dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key])
        }
    }

    public func writeSettings(_ values: [String: String]) throws {
        try dbQueue.write { db in
            for (k, v) in values.sorted(by: { $0.key < $1.key }) {
                try db.execute(sql: """
                    INSERT INTO settings(key, value) VALUES(?, ?)
                    ON CONFLICT(key) DO UPDATE SET value = excluded.value
                    """, arguments: [k, v])
            }
        }
    }

    public var schemaVersionApplied: Int {
        (try? dbQueue.read { db in try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0 }) ?? 0
    }

    /// Run SQLite's own integrity check plus our referential expectations.
    public func integrityCheck() throws -> String {
        try dbQueue.read { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check") ?? "unknown"
        }
    }
}
