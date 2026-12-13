import AppKit
import PhotonsCatalog
import PhotonsFileAccess
import PhotonsLocalization

extension EditorWindowController {
    @objc func mergeLibrariesAction(_ sender: Any?) {
        startLibraryTransfer { try await $0.mergeLibraries() }
    }
}

extension LibraryTransfer {
    static func inputPanel(adding: Bool) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("libraryTransfer.merge")
        panel.message = L10n.tr(adding ? "libraryTransfer.addMore" : "libraryTransfer.selectLibraries")
        panel.prompt = L10n.tr("libraryTransfer.select")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.treatsFilePackagesAsDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        return panel
    }

    static func destinations(_ sources: [URL]) -> NSPopUpButton {
        let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
        choices.addItem(withTitle: L10n.tr("libraryTransfer.new"))
        choices.menu?.addItem(.separator())
        let group = NSMenuItem(title: L10n.tr("libraryTransfer.replace"), action: nil, keyEquivalent: "")
        group.isEnabled = false
        choices.menu?.addItem(group)
        for (index, source) in sources.enumerated() {
            let path = source.deletingLastPathComponent().path
            let item = NSMenuItem(title: "\(index + 1). \(source.lastPathComponent) — \(path)", action: nil, keyEquivalent: "")
            item.toolTip = source.path
            item.representedObject = source
            item.tag = index + 1
            choices.menu?.addItem(item)
        }
        choices.selectItem(at: 0)
        return choices
    }

    static func mergedOutput(in folder: URL, named raw: String) throws -> URL {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (name as NSString).pathExtension.lowercased() == LibraryLayout.packageExtension {
            name = (name as NSString).deletingPathExtension
        }
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
              !name.contains("\0"), name.utf8.count < 225,
              !LibraryMerge.canonical(folder).pathComponents.contains(where: {
                  ($0 as NSString).pathExtension.lowercased() == LibraryLayout.packageExtension
              }) else { throw CatalogError.fileOperationFailed(L10n.tr("libraryTransfer.invalidName")) }
        return newPackage(in: folder, name: name)
    }

    private func chooseNewOutput() throws -> (URL, FileAccess) {
        // A directory grant also covers the temporary sibling used for an atomic save.
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = L10n.tr("libraryTransfer.saveAs")
        panel.prompt = L10n.tr("libraryTransfer.continue")
        let name = NSTextField(string: L10n.tr("libraryTransfer.mergedName"))
        name.setAccessibilityLabel(L10n.tr("libraryTransfer.name"))
        name.placeholderString = L10n.tr("libraryTransfer.name")
        let label = NSTextField(labelWithString: L10n.tr("libraryTransfer.name"))
        let row = NSStackView(views: [label, name])
        row.orientation = .horizontal
        row.spacing = 12
        row.frame = NSRect(x: 0, y: 0, width: 400, height: 36)
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        panel.accessoryView = row
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let folder = panel.url else { throw CancellationError() }
        let access = FileAccess(folder)
        return (try Self.mergedOutput(in: folder, named: name.stringValue), access)
    }

    func mergeLibraries() async throws {
        var sources: [URL] = [], grants: [FileAccess] = []
        defer { withExtendedLifetime(grants) {} }
        var picking = true
        while true {
            if picking {
                let panel = Self.inputPanel(adding: sources.count == 1)
                if panel.runModal() == .OK {
                    for url in panel.urls {
                        let grant = FileAccess(url)
                        guard url.pathExtension.lowercased() == LibraryLayout.packageExtension,
                              FileManager.default.fileExists(atPath: LibraryLayout(packageURL: url).databaseURL.path) else {
                            _ = ask(L10n.tr("libraryTransfer.invalidMerge"), url.path, [L10n.tr("libraryTransfer.done")])
                            continue
                        }
                        if sources.contains(where: { LibraryMerge.canonical(url) == LibraryMerge.canonical($0) }) { continue }
                        sources.append(url)
                        grants.append(grant)
                    }
                } else if sources.count < 2 { return }
                if sources.count < 2 { continue }
            }

            let alert = NSAlert()
            alert.messageText = L10n.tr("libraryTransfer.destination", String(sources.count))
            alert.informativeText = L10n.tr("libraryTransfer.destinationHint")
            let list = MergeSourceList(sources)
            alert.accessoryView = list.view
            alert.addButton(withTitle: L10n.tr("libraryTransfer.continue"))
            alert.addButton(withTitle: L10n.tr("libraryTransfer.add"))
            let remove = alert.addButton(withTitle: L10n.tr("libraryTransfer.remove"))
            remove.isEnabled = false
            list.onSelection = { remove.isEnabled = $0 }
            alert.addButton(withTitle: L10n.tr("libraryTransfer.cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                if let existing = list.destination.selectedItem?.representedObject as? URL {
                    try await merge(sources, to: existing, replacing: true)
                } else {
                    let (output, access) = try chooseNewOutput()
                    defer { withExtendedLifetime(access) {} }
                    try await merge(sources, to: output, replacing: false)
                }
                return
            case .alertSecondButtonReturn: picking = true
            case .alertThirdButtonReturn:
                for index in list.table.selectedRowIndexes.reversed() {
                    sources.remove(at: index)
                    grants.remove(at: index)
                }
                picking = sources.count < 2
            default: return
            }
        }
    }
}

@MainActor
private final class MergeSourceList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 184))
    let table = NSTableView()
    let destination: NSPopUpButton
    let sources: [URL]
    var onSelection: ((Bool) -> Void)?

    init(_ sources: [URL]) {
        self.sources = sources
        destination = LibraryTransfer.destinations(sources)
        super.init()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 42, width: 420, height: 142))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let column = NSTableColumn(identifier: .init("source"))
        column.width = 398
        table.addTableColumn(column)
        table.rowHeight = 40
        table.headerView = nil
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.delegate = self
        table.dataSource = self
        scroll.documentView = table
        view.addSubview(scroll)
        view.addSubview(destination)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { sources.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        onSelection?(!table.selectedRowIndexes.isEmpty)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let url = sources[row]
        let title = NSTextField(labelWithString: "\(row + 1). \(url.lastPathComponent)")
        title.font = .systemFont(ofSize: 13, weight: .medium)
        let path = NSTextField(labelWithString: url.deletingLastPathComponent().path)
        path.font = .systemFont(ofSize: 11)
        path.textColor = .secondaryLabelColor
        for label in [title, path] { label.lineBreakMode = .byTruncatingMiddle }
        let stack = NSStackView(views: [title, path])
        stack.spacing = 1
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.toolTip = url.path
        return stack
    }
}
