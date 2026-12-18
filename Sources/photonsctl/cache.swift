import Foundation
import PhotonsCatalog
import PhotonsCore

// MARK: - photonsctl cache trim <pkg> [--json]  (673)

func cmdCache(_ a: Args) throws {
    if let first = a.positional.first {
        switch first {
        case "trim": try cmdCacheTrim(a)
        case "sweep": try cmdCacheSweep(a)
        default:
            die("unknown cache subcommand '\(first)' (try: cache [--dir <dir>] [--evict --limit-gb N] | cache trim <pkg> | cache sweep <pkg>)")
        }
    } else {
        try cmdLinearCache(a)
    }
}

/// 既有线性解码缓存命令（`photonsctl cache [--dir <dir>] [--evict --limit-gb 20]`），673 原样保留。
private func cmdLinearCache(_ a: Args) throws {
    let dir = URL(fileURLWithPath: ((a.value("--dir") ?? "~/Library/Caches/Photons/linear") as NSString).expandingTildeInPath)
    let store = try LinearImageStore(directory: dir)
    note(String(format: "cache dir   %@", dir.path))
    note(String(format: "total       %.1f MB", Double(store.totalBytes()) / 1e6))
    if a.has("--evict") {
        var gb = 20.0
        if let raw = a.value("--limit-gb") {
            guard let v = Double(raw), v.isFinite, v >= 0 else {
                die("--limit-gb expects a non-negative number")
            }
            gb = v
        }
        let scaled = gb * 1_000_000_000
        let keepBytes: Int64 = scaled >= Double(Int64.max) ? Int64.max : Int64(scaled)
        store.evict(keepingBytes: keepBytes)
        note(String(format: "after evict %.1f MB (limit %.0f GB)", Double(store.totalBytes()) / 1e6, gb))
    }
}

private func cmdCacheTrim(_ a: Args) throws {
    guard a.positional.count >= 2 else {
        die("cache trim <pkg> [--json] [--budget-mb N] [--max-files N]")
    }
    let pkg = URL(fileURLWithPath: (a.positional[1] as NSString).expandingTildeInPath)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: pkg.path, isDirectory: &isDir), isDir.boolValue else {
        die("no such library: \(pkg.path)")
    }
    let layout = LibraryLayout(packageURL: pkg)
    let cache: ThumbnailCache
    do {
        cache = try ThumbnailCache(layout: layout)
    } catch {
        die("cannot open thumbnail cache: \(error.localizedDescription)")
    }
    if let raw = a.value("--budget-mb") {
        guard let mb = Double(raw), mb.isFinite, mb >= 0 else {
            die("--budget-mb expects a non-negative number")
        }
        let scaled = mb * 1_000_000
        let bytes: Int64 = scaled >= Double(Int64.max) ? Int64.max : Int64(scaled)
        cache.policy.budgetBytes = bytes
    }
    if let raw = a.value("--max-files") {
        guard let n = Int(raw), n >= 0 else {
            die("--max-files expects a non-negative integer")
        }
        cache.policy.maxFiles = n
    }
    let report = cache.trim()
    if a.has("--json") {
        note(jsonLine([
            "before": report.totalBefore,
            "after": report.totalAfter,
            "evicted": report.evicted,
            "freed_bytes": report.freedBytes,
            "shadowed_previews": report.shadowedPreviews,
            "stale_large": report.staleLarge,
            "lru": report.lru,
            "temp_files": report.tempFiles,
        ]))
    } else {
        note("before     \(report.totalBefore)")
        note("after      \(report.totalAfter)")
        note("evicted    \(report.evicted)")
        note("freed_bytes \(report.freedBytes)")
        note("temp_files \(report.tempFiles)")
    }
}

// MARK: - photonsctl cache sweep <pkg> [--json]  (680)

private func cmdCacheSweep(_ a: Args) throws {
    guard a.positional.count >= 2 else {
        die("cache sweep <pkg> [--json]")
    }
    let pkg = URL(fileURLWithPath: (a.positional[1] as NSString).expandingTildeInPath)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: pkg.path, isDirectory: &isDir), isDir.boolValue else {
        die("no such library: \(pkg.path)")
    }
    let catalog = openLibrary(a, index: 1)
    let cache: ThumbnailCache
    do {
        cache = try ThumbnailCache(layout: catalog.layout)
    } catch {
        die("cannot open thumbnail cache: \(error.localizedDescription)")
    }
    // Keep deleted assets' reachable keys: undeleting an asset must still hit its thumbnail.
    var filter = AssetFilter()
    filter.limit = Int.max
    filter.includeDeleted = true
    let assets = try catalog.assets(filter)
    var keys: [ThumbKey] = []
    var skipped = 0
    for asset in assets {
        let doc: EditModel
        do {
            doc = try catalog.develop(forAsset: asset.id)
        } catch {
            skipped += 1
            err("warning: skipping asset \(asset.id): \(error.localizedDescription)")
            continue
        }
        keys.append(ThumbKey.hdJPEG(contentHash: asset.contentHash, document: doc))
        // Retain the older HD HEIC family too, so this sweep never deletes files it does not own.
        keys.append(ThumbKey.hd(contentHash: asset.contentHash, document: doc))
    }
    let removed = cache.sweepUnreachable(knownKeys: keys)
    if a.has("--json") {
        note(jsonLine([
            "removed": removed,
            "keys": keys.count,
            "skipped": skipped,
        ]))
    } else {
        note("removed \(removed) (reachable keys \(keys.count), skipped \(skipped))")
    }
}
