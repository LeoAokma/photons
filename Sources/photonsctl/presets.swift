import Foundation
import PhotonsExport

// MARK: - photonsctl export presets [--dir <dir>] [--json]  (678)

func cmdExportPresets(_ a: Args) throws {
    let dir: URL
    if let raw = a.value("--dir") {
        dir = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
    } else {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        dir = base.appendingPathComponent("Photons/export-presets")
    }

    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
        die("no such presets directory: \(dir.path)")
    }

    let contents = try FileManager.default.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: nil, options: [])
    let files = contents
        .filter { $0.pathExtension.lowercased() == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }

    var rows: [[String: Any]] = []
    var lines: [String] = []
    for file in files {
        let filename = file.lastPathComponent
        let id = file.deletingPathExtension().lastPathComponent
        do {
            let preset = try ExportPreset.load(from: file)
            let name = preset.name ?? ""
            let format = preset.format.rawValue
            rows.append([
                "file": filename,
                "id": id,
                "readable": true,
                "name": name,
                "format": format,
            ])
            lines.append("\(filename)\t\(name.isEmpty ? "-" : name)\t\(format)")
        } catch {
            let desc = String(describing: error)
            rows.append([
                "file": filename,
                "id": id,
                "readable": false,
                "name": "",
                "format": "",
                "error": desc,
            ])
            lines.append("\(filename)\tUNREADABLE\t\(desc)")
        }
    }

    if a.has("--json") {
        note(jsonLine(rows))
    } else {
        for line in lines { note(line) }
    }
}
