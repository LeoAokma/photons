import Foundation
import PhotonsCatalog

// MARK: - photonsctl library …   (M2 has no UI; this is the whole product surface for now)

private struct SavedFilterPayload: Decodable {
    struct Slot: Decodable { let dimension: String; let values: [String] }
    let version: Int?
    let slots: [Slot]
}

func jsonLine(_ object: Any) -> String {
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
          let s = String(data: data, encoding: .utf8) else { return "{}" }
    return s
}

func openLibrary(_ a: Args, index: Int) -> Catalog {
    let pkg = a.positional[index]
    let url = URL(fileURLWithPath: (pkg as NSString).expandingTildeInPath)
    do { return try Catalog.open(at: url) } catch { die("\(error.localizedDescription)") }
}

/// 695 — strict `YYYY-MM-DD` calendar date for `library assets --since` (no `2026-02-30`, no `2026-1-1`).
private func isValidLocalDateArgument(_ s: String) -> Bool {
    let scalars = Array(s.unicodeScalars)
    guard scalars.count == 10, scalars[4] == "-", scalars[7] == "-" else { return false }
    for (i, u) in scalars.enumerated() where i != 4 && i != 7 {
        guard u.value >= 48, u.value <= 57 else { return false }   // ASCII digits only
    }
    func number(_ range: Range<Int>) -> Int {
        range.reduce(0) { $0 * 10 + Int(scalars[$1].value - 48) }
    }
    let y = number(0..<4), m = number(5..<7), d = number(8..<10)
    guard (1...12).contains(m), (1...31).contains(d) else { return false }
    var comps = DateComponents(); comps.year = y; comps.month = m; comps.day = d
    return comps.isValidDate(in: Calendar(identifier: .gregorian))
}

/// `<名字或 id>` → 相册行。名字大小写不敏感、必须唯一命中；打错名字是错误而不是"什么都不做"，
/// 因为一个静默的空操作会让人以为照片进了相册。
func resolveAlbum(_ catalog: Catalog, _ key: String) throws -> AlbumSummary {
    if let byID = try catalog.album(id: key) { return byID }
    if let byName = try catalog.album(named: key) { return byName }
    die("no album '\(key)'")
}

func cmdLibrary(_ a: Args) throws {
    guard let sub = a.positional.first else {
        die("library needs a subcommand: create | import | rescan | asset | asset-delete | asset-restore | assets | stats | verify | develop"
            + " | copy-settings | paste-settings | albums | album-create | album-path | album-rename | album-sort | album-delete"
            + " | album-add | album-remove | album-assets"
            + " | keywords | keyword-add | keyword-remove | keyword-set"
            + " | keyword-rename | keyword-delete | keyword-prune"
            + " | saved-filters | saved-filter-save | saved-filter-delete | saved-filter-rename")
    }

    switch sub {
    case "develop":
        try cmdLibraryDevelop(a)

    // M5: the settings clipboard. Both sides parse their own options (`preset.swift`) so `--asset`
    // does not have to be registered in `main.swift`'s `valueFlags`.
    case "copy-settings":
        try cmdLibraryCopySettings()

    case "paste-settings":
        try cmdLibraryPasteSettings()

    case "create":
        guard a.positional.count >= 2 else { die("library create <pkg>") }
        let url = URL(fileURLWithPath: (a.positional[1] as NSString).expandingTildeInPath)
        guard url.pathExtension == LibraryLayout.packageExtension else {
            die("library package must end in .\(LibraryLayout.packageExtension)")
        }
        let catalog = try Catalog.create(at: url)
        note("created    \(url.path)")
        note("schema     v\(catalog.schemaVersionApplied)")
        note("cache      \(catalog.layout.cacheDirectory.path)")

    case "import":
        guard a.positional.count >= 3 else {
            die("library import <pkg> <src…> [--mode copy|reference] [--root id] [--rename T] [--json]")
        }
        let catalog = openLibrary(a, index: 1)
        let sources = a.positional.dropFirst(2).map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
        }
        var options = ImportOptions()
        if let m = a.value("--mode") {
            guard let mode = ManagementMode(rawValue: m) else { die("--mode must be copy or reference") }
            options.mode = mode
        }
        options.rootID = a.value("--root")
        options.renameTemplate = a.value("--rename")
        options.interruptAfter = a.value("--test-interrupt-after").flatMap(Int.init)

        let service = ImportService(catalog: catalog)
        let summary = try service.run(sources: sources, options: options) { line in
            if !a.has("--json") { note(line) }
        }
        if a.has("--json") {
            note(jsonLine([
                "session": summary.sessionId,
                "total": summary.total, "added": summary.added, "moved": summary.moved,
                "duplicate": summary.duplicate, "unchanged": summary.unchanged, "failed": summary.failed,
                "sidecars": summary.ignoredSidecars, "seconds": summary.seconds,
            ]))
        } else {
            note("session    \(summary.sessionId)")
            note("result     \(summary.text)")
            if summary.ignoredSidecars > 0 {
                note("sidecars   \(summary.ignoredSidecars) .xmp/AAE files ignored (policy: embedded XMP only)")
            }
        }
        if summary.failed > 0 { exit(2) }

    case "rescan":
        guard a.positional.count >= 2 else { die("library rescan <pkg> [--root id]") }
        let catalog = openLibrary(a, index: 1)
        let roots = try catalog.refreshRootStatus()
        if !a.has("--json") {
            for r in roots { note("root       \(r.displayName)  \(r.status.rawValue)  \(r.pathHint)") }
        }
        // Re-walk each online root, importing anything new (dedupe makes this idempotent).
        let service = ImportService(catalog: catalog)
        var summary = ImportSummary()
        for root in roots where root.status == .online {
            let url = URL(fileURLWithPath: root.pathHint, isDirectory: true)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            var opts = ImportOptions(mode: root.managementMode)
            opts.rootID = root.id
            let s = try service.run(sources: [url], options: opts)
            summary.total += s.total; summary.added += s.added
            summary.duplicate += s.duplicate; summary.unchanged += s.unchanged
            summary.moved += s.moved
            summary.failed += s.failed
        }
        // The import walk says "what is new"; it says nothing about rows whose file the Finder took
        // away. Re-derive `assets.missing` here too, so a rescan is a full answer to "what changed
        // on disk?" and not half of one.
        let availability = try catalog.refreshAvailability()
        if a.has("--json") {
            // **One object, not two.** This used to `note()` the import summary and then a second
            // `{"availability": …}` line, which broke every consumer that parses the output as a
            // single JSON document (`M2 acceptance §4` died with `Extra data: line 2 column 1`).
            // The availability block is a nested key, so an old reader that only looks at the top
            // level keeps working unchanged.
            note(jsonLine(["total": summary.total, "added": summary.added, "moved": summary.moved,
                           "duplicate": summary.duplicate, "unchanged": summary.unchanged,
                           "failed": summary.failed,
                           "availability": ["checked": availability.checked,
                                            "missing": availability.missing,
                                            "relinked": availability.relinked,
                                            "offlineRoots": availability.offlineRoots]]))
        } else {
            note("rescan     \(summary.text)")
            note("available  \(availability.summary)")
        }

    case "asset":
        guard a.positional.count >= 3 else { die("library asset <pkg> <id> [--json]") }
        let catalog = openLibrary(a, index: 1)
        let id = a.positional[2]
        guard let asset = try catalog.asset(id: id) else { die("no asset with id '\(id)'") }
        if a.has("--json") {
            let albumIds = try catalog.albumMemberships(assetIDs: [asset.id])[asset.id] ?? []
            note(jsonLine([
                "id": asset.id,
                "sourceRootId": asset.sourceRootId,
                "relPath": asset.relPath,
                "filename": asset.filename,
                "ext": asset.ext,
                "kind": asset.kind.rawValue,
                "rating": asset.rating,
                "flag": asset.flag ?? "",
                "colorLabel": asset.colorLabel ?? "",
                "cameraKey": asset.cameraKey ?? "",
                "cameraMake": asset.cameraMake ?? "",
                "cameraModel": asset.cameraModel ?? "",
                "lens": asset.lens ?? "",
                "captureTimeSource": asset.captureTimeSource ?? "",
                "captureTime": asset.captureTime ?? "",
                "captureLocalDate": asset.captureLocalDate ?? "",
                "width": asset.width ?? 0,
                "height": asset.height ?? 0,
                "contentHash": asset.contentHash,
                "quickHash": asset.quickHash ?? "",
                "developVersion": asset.developVersion,
                "historyEnd": asset.historyEnd,
                "editTime": asset.editTime ?? "",
                "size": asset.size,
                "mtime": asset.mtime,
                "missing": asset.missing,
                "deleted": asset.deleted,
                "keywords": try catalog.keywords(forAsset: asset.id),
                "albumIds": albumIds,
                "stackId": asset.stackId ?? "",
                "stackRank": asset.stackRank,
                "renderVersion": asset.renderVersion,
                "importedAt": asset.importedAt,
                "checkedAt": asset.checkedAt ?? "",
            ]))
        } else {
            note("id  \(asset.id)")
            note("relPath  \(asset.relPath)")
            note("filename  \(asset.filename)")
            note("ext  \(asset.ext)")
            note("kind  \(asset.kind.rawValue)")
            note("rating  \(asset.rating)")
            note("flag  \(asset.flag ?? "")")
            note("colorLabel  \(asset.colorLabel ?? "")")
            note("cameraKey  \(asset.cameraKey ?? "")")
            note("captureTime  \(asset.captureTime ?? "")")
            note("captureLocalDate  \(asset.captureLocalDate ?? "")")
            note("width  \(asset.width ?? 0)")
            note("height  \(asset.height ?? 0)")
            note("contentHash  \(asset.contentHash)")
            note("size  \(asset.size)")
            note("mtime  \(asset.mtime)")
            let assetKeywords = try catalog.keywords(forAsset: asset.id)
            let assetAlbumIds = try catalog.albumMemberships(assetIDs: [asset.id])[asset.id] ?? []
            note("keywords  \(assetKeywords.joined(separator: ","))")
            note("albumIds  \(assetAlbumIds.joined(separator: ","))")
            note("missing  \(asset.missing)")
            note("deleted  \(asset.deleted)")
            note("cameraMake  \(asset.cameraMake ?? "")")
            note("cameraModel  \(asset.cameraModel ?? "")")
            note("lens  \(asset.lens ?? "")")
            note("captureTimeSource  \(asset.captureTimeSource ?? "")")
            note("quickHash  \(asset.quickHash ?? "")")
            note("developVersion  \(asset.developVersion)")
            note("historyEnd  \(asset.historyEnd)")
            note("editTime  \(asset.editTime ?? "")")
            note("stackId  \(asset.stackId ?? "")")
            note("stackRank  \(asset.stackRank)")
            note("renderVersion  \(asset.renderVersion)")
            note("importedAt  \(asset.importedAt)")
            note("checkedAt  \(asset.checkedAt ?? "")")
        }

    case "asset-delete":
        guard a.positional.count >= 3 else { die("library asset-delete <pkg> <asset-id…>") }
        let catalog = openLibrary(a, index: 1)
        let ids = Array(a.positional.dropFirst(2))
        for id in ids { guard try catalog.asset(id: id) != nil else { die("no asset with id '\(id)'") } }
        for id in ids { try catalog.setDeleted(true, forAsset: id) }
        note(jsonLine(["deleted": ids.count]))

    case "asset-restore":
        guard a.positional.count >= 3 else { die("library asset-restore <pkg> <asset-id…>") }
        let catalog = openLibrary(a, index: 1)
        let ids = Array(a.positional.dropFirst(2))
        for id in ids { guard try catalog.asset(id: id) != nil else { die("no asset with id '\(id)'") } }
        for id in ids { try catalog.setDeleted(false, forAsset: id) }
        note(jsonLine(["restored": ids.count]))

    case "assets":
        guard a.positional.count >= 2 else {
            die("library assets <pkg> [--search text] [--keyword name]… [--flag pick|reject] [--color red|orange|yellow|green|blue|purple] [--saved-filter name] [--rating N] [--camera key] [--since YYYY-MM-DD] [--album name] [--kind raw|jpeg|heic] [--limit N] [--offset N] [--sort name|rating|date] [--json]")
        }
        let catalog = openLibrary(a, index: 1)
        var filter = AssetFilter()
        if let rawKey = a.value("--saved-filter") {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                let saved = try? catalog.savedFilter(named: key)
                guard let saved else { die("no saved filter named '\(key)'") }
                let payload: SavedFilterPayload
                do {
                    payload = try JSONDecoder().decode(SavedFilterPayload.self,
                                                       from: Data(saved.filterJSON.utf8))
                } catch {
                    die("saved filter '\(saved.name)' is not decodable")
                }
                if let version = payload.version, version != 1 {
                    die("saved filter '\(saved.name)' is not decodable")
                }
                for slot in payload.slots {
                    guard let dim = FilterDimension(rawValue: slot.dimension) else { continue }
                    for raw in slot.values {
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            filter.criteria.append(FilterCriterion(dimension: dim, value: trimmed))
                        }
                    }
                }
            }
        }
        if let raw = a.value("--rating") {
            guard let n = Int(raw), (0...5).contains(n) else {
                die("--rating expects an integer 0...5")
            }
            filter.ratingAtLeast = n
        }
        filter.filenameContains = a.value("--search")
        if let raw = a.value("--kind") {
            let k = raw.lowercased()
            guard let kind = AssetKind(rawValue: k) else {
                die("--kind must be raw, jpeg or heic")
            }
            filter.kindEquals = kind.rawValue
        }
        filter.cameraKey = a.value("--camera")
        if let raw = a.value("--since") {
            guard isValidLocalDateArgument(raw) else { die("--since expects a date as YYYY-MM-DD") }
            filter.sinceLocalDate = raw
        }
        if let raw = a.value("--limit") {
            guard let n = Int(raw), n > 0 else {
                die("--limit expects a positive integer")
            }
            filter.limit = n
        }
        if let rawOffset = a.value("--offset") {
            guard let n = Int(rawOffset), n >= 0 else {
                die("--offset expects a non-negative integer")
            }
            filter.offset = n
        }
        let sortRaw = a.value("--sort")
        if let sortRaw, !["name", "rating", "date"].contains(sortRaw) {
            die("--sort must be name, rating or date")
        }
        filter.includeDeleted = a.has("--deleted")
        for raw in a.all("--keyword") {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                filter.criteria.append(FilterCriterion(dimension: .keyword, value: name))
            }
        }
        if let rawFlag = a.value("--flag") {
            let flag = rawFlag.lowercased()
            guard flag == "pick" || flag == "reject" else {
                die("--flag must be pick or reject")
            }
            filter.flagEquals = flag
        }
        if let rawColor = a.value("--color") {
            let color = rawColor.lowercased()
            guard ColorLabelNames.all.contains(color) else {
                die("--color must be one of \(ColorLabelNames.all.joined(separator: "|"))")
            }
            filter.colorLabelEquals = color
        }
        // `--album <名字或 id>`（078 B10）：把「点相册 → 网格只显示成员」这条验收也做成命令行，
        // 这样它可以在真实库上跑，而不是只在单测里成立。
        if let wanted = a.value("--album") {
            let album = try resolveAlbum(catalog, wanted)
            filter.albumIds = [album.id]
        }

        let started = CFAbsoluteTimeGetCurrent()
        var assets = try catalog.assets(filter)
        let elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000
        if let sortRaw {
            func byName(_ lhs: Asset, _ rhs: Asset) -> Bool {
                let c = lhs.filename.localizedStandardCompare(rhs.filename)
                if c != .orderedSame { return c == .orderedAscending }
                return lhs.id < rhs.id
            }
            switch sortRaw {
            case "name":
                assets.sort(by: byName)
            case "rating":
                assets.sort { lhs, rhs in
                    if lhs.rating != rhs.rating { return lhs.rating > rhs.rating }
                    return byName(lhs, rhs)
                }
            case "date":
                assets.sort { lhs, rhs in
                    let lt = lhs.captureTime ?? ""
                    let rt = rhs.captureTime ?? ""
                    if lt != rt { return lt > rt }
                    return byName(lhs, rhs)
                }
            default:
                break
            }
        }

        if a.has("--json") {
            let keywordsByAsset = try catalog.keywords(forAssets: assets.map(\.id))
            let albumIdsByAsset = try catalog.albumMemberships(assetIDs: assets.map(\.id))
            note(jsonLine(assets.map { [
                "id": $0.id, "sourceRootId": $0.sourceRootId,
                "relPath": $0.relPath, "rating": $0.rating,
                "cameraKey": $0.cameraKey ?? "",
                "cameraMake": $0.cameraMake ?? "",
                "cameraModel": $0.cameraModel ?? "",
                "lens": $0.lens ?? "",
                "captureTimeSource": $0.captureTimeSource ?? "",
                "capture": $0.captureTime ?? "",
                "localDate": $0.captureLocalDate ?? "",
                "captureLocalDate": $0.captureLocalDate ?? "", "kind": $0.kind.rawValue,
                "filename": $0.filename, "ext": $0.ext,
                "flag": $0.flag ?? "", "colorLabel": $0.colorLabel ?? "",
                "width": $0.width ?? 0, "height": $0.height ?? 0,
                "missing": $0.missing, "deleted": $0.deleted,
                "keywords": keywordsByAsset[$0.id] ?? [],
                "albumIds": albumIdsByAsset[$0.id] ?? [],
                "stackId": $0.stackId ?? "",
                "stackRank": $0.stackRank,
                "quickHash": $0.quickHash ?? "",
                "developVersion": $0.developVersion,
                "historyEnd": $0.historyEnd,
                "editTime": $0.editTime ?? "",
                "renderVersion": $0.renderVersion,
                "importedAt": $0.importedAt,
                "checkedAt": $0.checkedAt ?? "",
            ] }))
        } else {
            for asset in assets {
                let stars = String(repeating: "*", count: max(0, asset.rating))
                note("\(asset.captureLocalDate ?? "----------")  \(stars.padding(toLength: 5, withPad: " ", startingAt: 0))  \(asset.relPath)")
            }
            note(String(format: "… %d rows in %.1f ms", assets.count, elapsed))
        }

    // MARK: 相册（078 B10）

    // 动词与表一一对应：建 / 改名 / 删 / 加入 / 移出 / 列出成员。每个动词一次事务，
    // 输出逐行可比（`--json` 给脚本）。**删相册不删照片**在这一层也看得见 ——
    // `album-delete` 打印操作后的 `photos` 总数，验收脚本比的就是它。

    case "albums":
        guard a.positional.count >= 2 else { die("library albums <pkg> [--json]") }
        let catalog = openLibrary(a, index: 1)
        let albums = try catalog.albums()
        if a.has("--json") {
            note(jsonLine(albums.map {
                ["id": $0.id, "name": $0.name, "count": $0.count, "sort": $0.sort,
                 "parentId": $0.parentId ?? "", "createdAt": $0.createdAt]
            }))
        } else {
            for album in albums { note("album      \(album.count)\t\(album.name)\t\(album.id)") }
            note("albums     \(albums.count)  memberships \(albums.reduce(0) { $0 + $1.count })")
        }

    case "album-create":
        guard a.positional.count >= 3 else { die("library album-create <pkg> <name> [--parent <album>] [--json]") }
        let catalog = openLibrary(a, index: 1)
        var parentId: String? = nil
        if let raw = a.value("--parent") {
            parentId = try resolveAlbum(catalog, raw).id
        }
        let album = try catalog.createAlbum(named: a.positional[2], parentId: parentId)
        if a.has("--json") {
            note(jsonLine(["id": album.id, "name": album.name, "count": 0,
                           "parentId": album.parentId ?? ""]))
        } else {
            note("created    \(album.name)  \(album.id)")
        }

    case "album-path":
        guard a.positional.count >= 3 else { die("library album-path <pkg> <album> [--json]") }
        let catalog = openLibrary(a, index: 1)
        let album = try resolveAlbum(catalog, a.positional[2])
        let byId = Dictionary(uniqueKeysWithValues: try catalog.albums().map { ($0.id, $0) })
        var chain: [AlbumSummary] = []
        var seen = Set<String>()
        var current: AlbumSummary? = album
        while let a = current, seen.insert(a.id).inserted {
            chain.append(a)
            current = a.parentId.flatMap { byId[$0] }
        }
        chain.reverse()
        if a.has("--json") {
            note(jsonLine(chain.map { ["id": $0.id, "name": $0.name] }))
        } else {
            note(chain.map(\.name).joined(separator: " / "))
        }

    case "album-rename":
        guard a.positional.count >= 4 else { die("library album-rename <pkg> <album> <new name> [--json]") }
        let catalog = openLibrary(a, index: 1)
        let album = try resolveAlbum(catalog, a.positional[2])
        let renamed = try catalog.renameAlbum(id: album.id, to: a.positional[3])
        if a.has("--json") {
            note(jsonLine(["id": renamed.id, "oldName": album.name, "newName": renamed.name]))
        } else {
            note("renamed    \(album.name) → \(renamed.name)  \(renamed.id)")
        }

    case "album-sort":
        guard a.positional.count >= 4 else { die("library album-sort <pkg> <album> <sort>") }
        let catalog = openLibrary(a, index: 1)
        let album = try resolveAlbum(catalog, a.positional[2])
        guard let sort = Int(a.positional[3]) else { die("album-sort needs an integer sort") }
        let ok = try catalog.setAlbumSort(id: album.id, sort: sort)
        note(jsonLine(["sorted": ok]))

    case "album-delete":
        guard a.positional.count >= 3 else { die("library album-delete <pkg> <album> [--json]") }
        let catalog = openLibrary(a, index: 1)
        let album = try resolveAlbum(catalog, a.positional[2])
        let report = try catalog.deleteAlbum(id: album.id)
        let photos = try catalog.stats().total
        if a.has("--json") {
            note(jsonLine(["albums": report.albums, "entries": report.entries, "photos": photos]))
        } else {
            note("deleted    albums \(report.albums)  entries \(report.entries)  photos \(photos)")
        }

    case "album-add", "album-remove":
        guard a.positional.count >= 4 else {
            die("library \(sub) <pkg> <album> <assetId…>")
        }
        let catalog = openLibrary(a, index: 1)
        let album = try resolveAlbum(catalog, a.positional[2])
        let ids = Array(a.positional.dropFirst(3))
        let changed = sub == "album-add"
            ? try catalog.addAssets(ids, toAlbum: album.id)
            : try catalog.removeAssets(ids, fromAlbum: album.id)
        let count = try catalog.albumAssetCount(album.id)
        if a.has("--json") {
            note(jsonLine(["album": album.id, "changed": changed, "count": count]))
        } else {
            note("\(sub == "album-add" ? "added     " : "removed   ") \(changed)  album \(album.name) now \(count)")
        }

    case "album-assets":
        guard a.positional.count >= 3 else { die("library album-assets <pkg> <album> [--json] [--details]") }
        let catalog = openLibrary(a, index: 1)
        let album = try resolveAlbum(catalog, a.positional[2])
        let ids = try catalog.albumAssetIDs(album.id)
        if a.has("--details") {
            let keywordsByAsset = try catalog.keywords(forAssets: ids)
            var rows: [[String: Any]] = []
            for id in ids {
                if let asset = try catalog.asset(id: id) {
                    rows.append([
                        "id": asset.id,
                        "relPath": asset.relPath,
                        "filename": asset.filename,
                        "rating": asset.rating,
                        "flag": asset.flag ?? "",
                        "colorLabel": asset.colorLabel ?? "",
                        "width": asset.width ?? 0,
                        "height": asset.height ?? 0,
                        "missing": asset.missing,
                        "deleted": asset.deleted,
                        "keywords": keywordsByAsset[asset.id] ?? [],
                    ])
                }
            }
            note(jsonLine(rows))
        } else if a.has("--json") {
            note(jsonLine(ids))
        } else {
            for id in ids { note("member     \(id)") }
            note("album      \(album.name)  \(ids.count) photos")
        }

    // MARK: 关键词

    case "keywords":
        try cmdLibraryKeywords(a)

    case "keyword-add":
        try cmdLibraryKeywordAdd(a)

    case "keyword-remove":
        try cmdLibraryKeywordRemove(a)

    case "keyword-set":
        try cmdLibraryKeywordSet(a)

    case "keyword-rename":
        try cmdLibraryKeywordRename(a)

    case "keyword-delete":
        try cmdLibraryKeywordDelete(a)

    case "keyword-prune":
        try cmdLibraryKeywordPrune(a)

    // MARK: 保存的筛选（643）

    case "saved-filters":
        try cmdLibrarySavedFilters()

    case "saved-filter-save":
        try cmdLibrarySavedFilterSave()

    case "saved-filter-delete":
        try cmdLibrarySavedFilterDelete()

    case "saved-filter-rename":
        try cmdLibrarySavedFilterRename()

    case "stats":
        guard a.positional.count >= 2 else { die("library stats <pkg>") }
        let catalog = openLibrary(a, index: 1)
        let stats = try catalog.stats()
        let integrity = try catalog.integrityCheck()
        if a.has("--json") {
            note(jsonLine([
                "assets": stats.total, "deleted": stats.deleted, "missing": stats.missing,
                "rated": stats.rated,
                "bytes": stats.bytes, "sessions": stats.sessions, "keywords": stats.keywords,
                "albums": stats.albums, "savedFilters": stats.savedFilters,
                "byKind": stats.byKind, "integrity": integrity,
                "roots": stats.byRoot.map { ["name": $0.root, "status": $0.status, "count": $0.count] },
                "schemaVersion": catalog.schemaVersionApplied,
            ]))
        } else {
            note("library    \(catalog.layout.packageURL.path)")
            note("schema     v\(catalog.schemaVersionApplied)  integrity \(integrity)")
            note("assets     \(stats.total)  deleted \(stats.deleted)  rated \(stats.rated)"
                 + String(format: "  %.1f MB", Double(stats.bytes) / 1e6))
            note("missing    \(stats.missing)")
            note("kinds      " + stats.byKind.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "  "))
            for r in stats.byRoot { note("root       \(r.root)  \(r.status)  \(r.count)") }
            note("sessions   \(stats.sessions)   keywords \(stats.keywords)")
            note("albums     \(stats.albums)  saved_filters \(stats.savedFilters)")
        }

    case "verify":
        guard a.positional.count >= 2 else { die("library verify <pkg> [--rehash]") }
        let catalog = openLibrary(a, index: 1)
        let report = try catalog.verify(rehash: a.has("--rehash"))
        if a.has("--json") {
            note(jsonLine([
                "integrity": report.integrity, "assets": report.assets,
                "missing": report.missingFiles, "orphans": report.unreferencedFiles,
                "badLedger": report.importFilesWithoutAsset, "hashMismatches": report.hashMismatches,
                "clean": report.isClean, "problems": report.problems,
            ]))
        } else {
            note("integrity  \(report.integrity)")
            note("assets     \(report.assets)")
            note("missing    \(report.missingFiles)")
            note("orphans    \(report.unreferencedFiles)")
            note("ledger     \(report.importFilesWithoutAsset) broken import_files rows")
            note("hashes     \(report.hashMismatches) mismatches\(a.has("--rehash") ? " (rehashed)" : " (not rehashed)")")
            for p in report.problems { note("  · " + p) }
            note(report.isClean ? "CLEAN" : "PROBLEMS")
        }
        exit(report.isClean ? 0 : 1)

    default:
        die("unknown library subcommand '\(sub)' (create|import|rescan|asset|asset-delete|asset-restore|assets|stats|verify|develop"
            + "|copy-settings|paste-settings|albums|album-create|album-path|album-rename|album-sort|album-delete"
            + "|album-add|album-remove|album-assets"
            + "|keywords|keyword-add|keyword-remove|keyword-set"
            + "|keyword-rename|keyword-delete|keyword-prune"
            + "|saved-filters|saved-filter-save|saved-filter-delete|saved-filter-rename)")
    }
}
