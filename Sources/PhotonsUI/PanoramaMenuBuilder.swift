import AppKit
import PhotonsCatalog
import PhotonsLocalization

/// 792 — 「合成全景」 right-click verb. One target class, shared by the grid, filmstrip and sidebar
/// so the three menus cannot drift apart.
@MainActor
public final class PanoramaMenuTarget: NSObject {
    public weak var session: CatalogSession?

    /// Test / host seam: when set, the click hands the current selection (library order) to the
    /// caller instead of opening the shared window.
    public var openHandler: (([Asset]) -> Void)?

    public init(session: CatalogSession?) {
        self.session = session
        super.init()
    }

    @objc public func openPressed(_ sender: Any?) {
        guard let session else { return }
        let assets = session.selectedAssets
        guard PanoramaMenuBuilder.unavailableReason(
            session: session, selectedIDs: assets.map(\.id)) == nil else { return }
        if let openHandler {
            openHandler(assets)
        } else {
            PanoramaWindowController.shared.open(session: session, assets: assets)
        }
    }
}

@MainActor
public enum PanoramaMenuBuilder {
    /// User's exact wording: 「合成全景」 — no ellipsis.
    public static let title = Loc.t("合成全景")

    /// Why the item is grey for this selection, or nil when it is usable. Shared by the menu row
    /// and the action's own re-check so a stale menu can never start a run.
    public static func unavailableReason(session: CatalogSession?, selectedIDs: [String]) -> String? {
        guard let session else { return Loc.t("未打开库") }
        guard selectedIDs.count >= 2 else { return Loc.t("至少需要选中两张照片") }
        guard selectedIDs.count <= 16 else {
            return Loc.t("最多支持 16 张照片（已选 {0} 张）", String(describing: selectedIDs.count))
        }
        let wanted = Set(selectedIDs)
        let selected = session.assets.filter { wanted.contains($0.id) }
        for asset in selected {
            let url = session.fileURL(for: asset)
            if asset.missing || url == nil
                || !FileManager.default.fileExists(atPath: url?.path ?? "") {
                return Loc.t("选中的照片有缺失文件：{0}", asset.filename)
            }
        }
        return nil
    }

    public static func item(session: CatalogSession?, target: PanoramaMenuTarget,
                            selectedIDs: [String]) -> NSMenuItem {
        let entry = NSMenuItem(title: title,
                               action: #selector(PanoramaMenuTarget.openPressed(_:)),
                               keyEquivalent: "")
        entry.target = target
        if let reason = unavailableReason(session: session, selectedIDs: selectedIDs) {
            entry.isEnabled = false
            entry.toolTip = reason
        } else {
            entry.isEnabled = true
            entry.toolTip = Loc.t("用选中的 {0} 张照片合成全景",
                                  String(describing: selectedIDs.count))
        }
        return entry
    }

    public static func attach(to menu: NSMenu, session: CatalogSession?, target: PanoramaMenuTarget,
                              selectedIDs: [String]) {
        for (index, existing) in menu.items.enumerated().reversed() where existing.title == title {
            if index + 1 < menu.items.count, menu.items[index + 1].isSeparatorItem {
                menu.removeItem(at: index + 1)
            }
            menu.removeItem(at: index)
        }
        var insertAt = 0
        if let hdrIndex = menu.items.firstIndex(where: { $0.title == HDRMenuBuilder.title }) {
            // Immediately after 「HDR 合成…」, before the separator the HDR builder left there.
            insertAt = hdrIndex + 1
        } else if let stackIndex = menu.items.firstIndex(where: { $0.title == StackMenuBuilder.title }) {
            insertAt = stackIndex + 1
        }
        menu.insertItem(item(session: session, target: target, selectedIDs: selectedIDs),
                        at: insertAt)
        // Keep a single separator after the row: reuse the one already there when present.
        if insertAt + 1 >= menu.items.count || !menu.items[insertAt + 1].isSeparatorItem {
            menu.insertItem(.separator(), at: insertAt + 1)
        }
    }
}
