import Foundation
import PhotonsCatalog

// MARK: - photonsctl cache trim <pkg> [--json]  (673)

func cmdCache(_ a: Args) throws {
    guard let sub = a.positional.first, sub == "trim" else {
        die("cache needs a subcommand: trim")
    }
    guard a.positional.count >= 2 else {
        die("cache trim <pkg> [--json]")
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
