import Foundation
import PhotonsCatalog

// MARK: - photonsctl maintain <pkg> [--json] [--vacuum]  (639)

func cmdMaintain(_ a: Args) throws {
    guard a.positional.count >= 1 else {
        die("maintain <pkg> [--json] [--vacuum]")
    }
    let catalog = openLibrary(a, index: 0)
    let h: CatalogHealth
    if a.has("--vacuum") {
        let before = try catalog.health()
        let after = try catalog.vacuum()
        if !a.has("--json") {
            note("vacuumed   freelist \(before.freelistCount) → \(after.freelistCount)"
                 + "  pages \(before.pageCount) → \(after.pageCount)")
        }
        h = after
    } else {
        h = try catalog.health()
    }

    if a.has("--json") {
        note(jsonLine([
            "integrity": h.integrityOK,
            "foreign_keys": h.foreignKeyViolations,
            "page_count": h.pageCount,
            "page_size": h.pageSize,
            "freelist": h.freelistCount,
            "assets": h.liveAssets,
            "deleted_assets": h.deletedAssets,
            "histograms": h.histogramRows,
            "history": h.historyRows,
            "keywords": h.keywordRows,
            "photo_keywords": h.photoKeywordRows,
            "albums": h.albumRows,
            "saved_filters": h.savedFilters,
            "missing_assets": h.missingAssets,
        ]))
    } else {
        note("integrity  \(h.integrityOK ? "ok" : "FAILED")")
        note("foreign_keys \(h.foreignKeyViolations)")
        note("pages      \(h.pageCount) × \(h.pageSize) bytes  bytes \(h.pageCount * h.pageSize)")
        note("freelist   \(h.freelistCount) pages")
        note("assets     \(h.liveAssets) live  \(h.deletedAssets) deleted")
        note("missing    \(h.missingAssets)")
        note("histograms \(h.histogramRows)")
        note("history    \(h.historyRows)")
        note("keywords   \(h.keywordRows)")
        note("photo_keywords \(h.photoKeywordRows)")
        note("albums     \(h.albumRows)")
        note("saved_filters \(h.savedFilters)")
    }
}
