import Foundation

/// Owned by MobileEngine. Keep the disposable directory's sizes and access dates in
/// memory, and rebuild after a restart, an external directory change or an I/O error.
struct MobilePreviewDiskCache {
    private struct Entry {
        let size: Int
        var date: Date
    }

    private let budget: Int
    private var entries: [String: Entry] = [:]
    private var stamp: Date?
    private(set) var bytes = 0
    private(set) var scans = 0

    init(budget: Int = 512 * 1024 * 1024) { self.budget = budget }

    mutating func reset() {
        entries.removeAll()
        bytes = 0
        stamp = nil
    }

    mutating func touch(_ url: URL, at date: Date = Date()) {
        do {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            entries[url.lastPathComponent]?.date = date
        } catch { reset() }
    }

    private func modified(_ directory: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: directory.path)[.modificationDate] as? Date
    }

    private mutating func scan(_ directory: URL) throws {
        reset()
        scans += 1
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, let size = values.fileSize else { continue }
            entries[url.lastPathComponent] = Entry(size: size, date: values.contentModificationDate ?? .distantPast)
            bytes += size
        }
    }

    mutating func write(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let current = try modified(directory)
            if stamp == nil || current != stamp { try scan(directory) }
            try data.write(to: url, options: .atomic)
            let next = Entry(size: data.count, date: Date())
            let previous = entries.updateValue(next, forKey: url.lastPathComponent)
            bytes += data.count - (previous?.size ?? 0)
            while bytes > budget, let oldest = entries.min(by: { $0.value.date < $1.value.date }) {
                try fm.removeItem(at: directory.appendingPathComponent(oldest.key))
                entries.removeValue(forKey: oldest.key)
                bytes -= oldest.value.size
            }
            stamp = try modified(directory)
        } catch {
            reset()
            throw error
        }
    }
}
