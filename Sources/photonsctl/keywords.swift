import Foundation
import PhotonsCatalog

func cmdLibraryKeywords(_ a: Args) throws {
    guard a.positional.count >= 2 else { die("library keywords <pkg> [--json]") }
    let catalog = openLibrary(a, index: 1)
    let keywords = try catalog.keywordCounts()
    if a.has("--json") {
        note(jsonLine(keywords.map { ["id": $0.id, "name": $0.name, "count": $0.assetCount] }))
    } else {
        for keyword in keywords { note("\(keyword.name)\t\(keyword.assetCount)") }
    }
}

func cmdLibraryKeywordAdd(_ a: Args) throws {
    guard a.positional.count >= 4 else {
        die("library keyword-add <pkg> <keyword> <asset-id…> [--json]")
    }
    let catalog = openLibrary(a, index: 1)
    let keyword = a.positional[2]
    let ids = Array(a.positional.dropFirst(3))
    let added = try catalog.addKeywords([keyword], toAssets: ids)
    note(jsonLine(["added": added, "keyword": keyword]))
}

func cmdLibraryKeywordRemove(_ a: Args) throws {
    guard a.positional.count >= 4 else {
        die("library keyword-remove <pkg> <keyword> <asset-id…> [--json]")
    }
    let catalog = openLibrary(a, index: 1)
    let keyword = a.positional[2]
    let ids = Array(a.positional.dropFirst(3))
    let removed = try catalog.removeKeywords([keyword], fromAssets: ids)
    note(jsonLine(["removed": removed, "keyword": keyword]))
}

func cmdLibraryKeywordSet(_ a: Args) throws {
    guard a.positional.count >= 4 else {
        die("library keyword-set <pkg> <asset-id> <keyword…> [--json]")
    }
    let catalog = openLibrary(a, index: 1)
    let assetID = a.positional[2]
    let names = Array(a.positional.dropFirst(3))
    let count = try catalog.setKeywords(names, forAsset: assetID)
    note(jsonLine(["count": count, "assetId": assetID]))
}

func cmdLibraryKeywordRename(_ a: Args) throws {
    guard a.positional.count >= 4 else {
        die("library keyword-rename <pkg> <old> <new>")
    }
    let catalog = openLibrary(a, index: 1)
    let renamed: Bool
    do {
        renamed = try catalog.renameKeyword(from: a.positional[2], to: a.positional[3])
    } catch {
        die("\(error.localizedDescription)")
    }
    note(jsonLine(["renamed": renamed, "oldName": a.positional[2], "newName": a.positional[3]]))
}

func cmdLibraryKeywordDelete(_ a: Args) throws {
    guard a.positional.count >= 3 else {
        die("library keyword-delete <pkg> <name>")
    }
    let catalog = openLibrary(a, index: 1)
    let deleted = try catalog.deleteKeyword(name: a.positional[2])
    note(jsonLine(["deleted": deleted, "name": a.positional[2]]))
}

func cmdLibraryKeywordPrune(_ a: Args) throws {
    guard a.positional.count >= 3 else {
        die("library keyword-prune <pkg>")
    }
    let catalog = openLibrary(a, index: 1)
    let pruned = try catalog.pruneUnusedKeywords()
    note(jsonLine(["pruned": pruned]))
}
