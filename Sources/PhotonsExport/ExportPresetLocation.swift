import Foundation

/// 679 — where named export presets live and how a CLI `--preset` argument resolves to a file.
public enum ExportPresetLocation {
    /// `~/Library/Application Support/Photons/export-presets` (same directory ExportPresetStore uses).
    public static func defaultDirectory(fileManager: FileManager = .default) -> URL {
        let support = fileManager.urls(for: .applicationSupportDirectory,
                                       in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("Photons/export-presets", isDirectory: true)
    }

    /// Resolve `input` (tilde-expanded):
    ///   1. an existing file at the expanded path → itself;
    ///   2. `directory/<input>` if it exists;
    ///   3. `directory/<input>.json` if it exists;
    /// otherwise nil. Never creates or writes anything.
    public static func resolve(_ input: String, directory: URL = defaultDirectory(),
                               fileManager: FileManager = .default) -> URL? {
        func regularFile(_ url: URL) -> URL? {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { return nil }
            return url.standardizedFileURL
        }

        let expanded = (input as NSString).expandingTildeInPath
        if let direct = regularFile(URL(fileURLWithPath: expanded)) { return direct }
        if let inDirectory = regularFile(directory.appendingPathComponent(input)) { return inDirectory }
        if let withExtension = regularFile(directory.appendingPathComponent(input + ".json")) {
            return withExtension
        }
        return nil
    }
}
