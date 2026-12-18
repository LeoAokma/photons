import Foundation
import PhotonsCatalog

// MARK: - photonsctl library saved-filters / saved-filter-save / saved-filter-delete (643)
//
// `--sort <S>` is not in `Args.valueFlags` (main.swift, not owned by this change), so parse the
// raw argv locally like `PresetCLI` does: `--sort newest` would otherwise leave `newest` as a
// stray positional. `--json` is a flag either way.

struct SavedFilterCLI {
    static let valueOptions: Set<String> = ["--sort"]
    static let flagOptions: Set<String> = ["--json"]

    var positional: [String] = []
    var values: [String: String] = [:]
    var flags: Set<String> = []

    init(_ argv: [String]) {
        var i = 0
        while i < argv.count {
            let token = argv[i]
            if let eq = token.firstIndex(of: "="), token.hasPrefix("--") {
                let name = String(token[token.startIndex..<eq])
                if Self.valueOptions.contains(name) {
                    values[name] = String(token[token.index(after: eq)...])
                    i += 1
                    continue
                }
            }
            if Self.valueOptions.contains(token) {
                if i + 1 < argv.count { values[token] = argv[i + 1]; i += 2 } else { i += 1 }
                continue
            }
            if Self.flagOptions.contains(token) || token.hasPrefix("--") {
                flags.insert(token)
                i += 1
                continue
            }
            positional.append(token)
            i += 1
        }
    }

    func value(_ name: String) -> String? { values[name] }
    func has(_ name: String) -> Bool { flags.contains(name) }
}

private func openSavedFilterCatalog(_ path: String) -> Catalog {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    do { return try Catalog.open(at: url) } catch { die("\(error.localizedDescription)") }
}

func cmdLibrarySavedFilters() throws {
    let cli = SavedFilterCLI(Array(CommandLine.arguments.dropFirst()))
    guard cli.positional.count >= 3 else { die("library saved-filters <pkg> [--json]") }
    let catalog = openSavedFilterCatalog(cli.positional[2])
    let filters = try catalog.savedFilters()
    if cli.has("--json") {
        note(jsonLine(filters.map { filter -> [String: Any] in
            [
                "id": filter.id,
                "name": filter.name,
                "sort": filter.sort.map { $0 as Any } ?? NSNull(),
                "createdAt": filter.createdAt,
                "filterJSON": filter.filterJSON,
            ]
        }))
    } else {
        for filter in filters {
            let sort = (filter.sort?.isEmpty == false) ? filter.sort! : "-"
            note("\(filter.name)\t\(sort)\t\(filter.filterJSON)")
        }
    }
}

func cmdLibrarySavedFilterSave() throws {
    let cli = SavedFilterCLI(Array(CommandLine.arguments.dropFirst()))
    guard cli.positional.count >= 5 else {
        die("library saved-filter-save <pkg> <name> <filter-json> [--sort S]")
    }
    let catalog = openSavedFilterCatalog(cli.positional[2])
    let saved = try catalog.saveNamedFilter(
        name: cli.positional[3],
        filterJSON: cli.positional[4],
        sort: cli.value("--sort")
    )
    note(jsonLine([
        "saved": true,
        "id": saved.id,
        "name": saved.name,
        "sort": saved.sort ?? "",
    ]))
}

func cmdLibrarySavedFilterDelete() throws {
    let cli = SavedFilterCLI(Array(CommandLine.arguments.dropFirst()))
    guard cli.positional.count >= 4 else {
        die("library saved-filter-delete <pkg> <name>")
    }
    let catalog = openSavedFilterCatalog(cli.positional[2])
    let deleted = try catalog.deleteNamedFilter(name: cli.positional[3])
    note(jsonLine(["deleted": deleted, "name": cli.positional[3]]))
}

func cmdLibrarySavedFilterRename() throws {
    let cli = SavedFilterCLI(Array(CommandLine.arguments.dropFirst()))
    guard cli.positional.count >= 5 else {
        die("library saved-filter-rename <pkg> <old> <new>")
    }
    let catalog = openSavedFilterCatalog(cli.positional[2])
    let renamed: Bool
    do {
        renamed = try catalog.renameNamedFilter(from: cli.positional[3], to: cli.positional[4]) != nil
    } catch {
        die("\(error.localizedDescription)")
    }
    note(jsonLine([
        "renamed": renamed,
        "oldName": cli.positional[3],
        "newName": cli.positional[4],
    ]))
}
