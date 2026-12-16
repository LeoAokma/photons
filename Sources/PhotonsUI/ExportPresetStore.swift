import Foundation
import Observation
import PhotonsExport

// MARK: - export presets on disk (099, 624)
//
// One preset per file under `~/Library/Application Support/Photons/export-presets/`. A user can back
// the folder up, sync it, or drop a preset in by hand and still see it in the sheet's popup.
//
// 624 — each file is tracked by its stable id (the file name without `.json`), not by re-deriving a
// file name from the display label. A hand-dropped `My Web.json` whose JSON says `"name": "My Web"`
// used to show up as `My Web` and then fail to load because lookup sanitised the label to
// `My-Web.json`. Entries remember the real URL instead.
@MainActor
@Observable
public final class ExportPresetStore {

    public struct Entry: Sendable, Equatable, Identifiable {
        /// Stable id: the file name without its extension (e.g. `My Web`).
        public let id: String
        /// The label in the JSON's `name`, or `id` when there is none.
        public let displayName: String
        public let url: URL
        public let isReadable: Bool
        /// Why parsing failed; non-nil whenever `isReadable == false`.
        public let error: String?

        public init(id: String, displayName: String, url: URL, isReadable: Bool, error: String?) {
            self.id = id
            self.displayName = displayName
            self.url = url
            self.isReadable = isReadable
            self.error = error
        }
    }

    public struct UnreadablePreset: Sendable, Equatable {
        public let id: String
        public let fileName: String
        public let reason: String

        public init(id: String, fileName: String, reason: String) {
            self.id = id
            self.fileName = fileName
            self.reason = reason
        }
    }

    public let directory: URL
    /// Every `.json` file in the directory, readable or not, in a stable order.
    public private(set) var entries: [Entry] = []
    /// Readable files that could not be decoded, with their file name and failure reason.
    public private(set) var unreadable: [UnreadablePreset] = []
    /// Display names of the readable entries, kept for callers that predate `entries`.
    public private(set) var names: [String] = []
    public private(set) var lastError: String?

    public init(directory: URL = ExportPresetStore.defaultDirectory) {
        self.directory = directory
        refresh()
    }

    public nonisolated static var defaultDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("Photons/export-presets", isDirectory: true)
    }

    public func refresh() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let files = try FileManager.default.contentsOfDirectory(at: directory,
                                                                    includingPropertiesForKeys: nil)
            var builtEntries: [Entry] = []
            var builtUnreadable: [UnreadablePreset] = []
            for file in files where file.pathExtension.lowercased() == "json" {
                let id = file.deletingPathExtension().lastPathComponent
                do {
                    let preset = try ExportPreset.load(from: file)
                    let displayName: String
                    if let name = preset.name, !name.isEmpty {
                        displayName = name
                    } else {
                        displayName = id
                    }
                    builtEntries.append(Entry(id: id, displayName: displayName, url: file,
                                              isReadable: true, error: nil))
                } catch {
                    let reason = error.localizedDescription
                    builtEntries.append(Entry(id: id, displayName: id, url: file,
                                              isReadable: false, error: reason))
                    builtUnreadable.append(UnreadablePreset(id: id,
                                                            fileName: file.lastPathComponent,
                                                            reason: reason))
                }
            }
            entries = builtEntries.sorted {
                $0.displayName == $1.displayName
                    ? $0.id < $1.id : $0.displayName < $1.displayName
            }
            names = entries.filter(\.isReadable).map(\.displayName).sorted()
            unreadable = builtUnreadable.sorted { $0.fileName < $1.fileName }
            lastError = nil
        } catch {
            entries = []
            unreadable = []
            names = []
            lastError = error.localizedDescription
        }
    }

    public func url(for name: String) -> URL {
        directory.appendingPathComponent(Self.safeFilename(name)).appendingPathExtension("json")
    }

    /// The actual file behind a display name, if one was seen by the last refresh.
    private func entry(named name: String) -> Entry? {
        entries.first(where: { $0.displayName == name })
    }

    /// The actual file behind a stable id, if one was seen by the last refresh.
    private func entry(id: String) -> Entry? {
        entries.first(where: { $0.id == id })
    }

    public func exists(named name: String) -> Bool {
        if entry(named: name) != nil { return true }
        return FileManager.default.fileExists(atPath: url(for: name).path)
    }

    @discardableResult
    public func save(_ preset: ExportPreset, named name: String) throws -> ExportPreset {
        var copy = preset
        copy.name = name
        let destination = entry(named: name)?.url ?? url(for: name)
        try copy.save(to: destination)
        refresh()
        return copy
    }

    public func load(named name: String) throws -> ExportPreset {
        let file = entry(named: name)?.url ?? url(for: name)
        return try ExportPreset.load(from: file)
    }

    public func load(id: String) throws -> ExportPreset {
        let file = entry(id: id)?.url
            ?? directory.appendingPathComponent(id).appendingPathExtension("json")
        return try ExportPreset.load(from: file)
    }

    public func delete(named name: String) throws {
        try remove(entry(named: name)?.url ?? url(for: name))
    }

    public func delete(id: String) throws {
        let file = entry(id: id)?.url
            ?? directory.appendingPathComponent(id).appendingPathExtension("json")
        try remove(file)
    }

    private func remove(_ file: URL) throws {
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        refresh()
    }

    /// A filename, not a path: separators and the characters macOS/Windows disagree about become
    /// `-`, whitespace too, and an empty name falls back to `preset`.
    public static func safeFilename(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|%\0")
        var out = ""
        for scalar in name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            if bad.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                out.append("-")
            } else {
                out.append(Character(scalar))
            }
        }
        while out.hasPrefix(".") { out.removeFirst() }
        return out.isEmpty ? "preset" : out
    }
}
