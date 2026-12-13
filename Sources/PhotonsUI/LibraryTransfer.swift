import AppKit
import PhotonsCatalog
import PhotonsFileAccess
import PhotonsLocalization
import UniformTypeIdentifiers

extension EditorWindowController {
    @objc func migrateLightroomAction(_ sender: Any?) {
        startLibraryTransfer { try await $0.migrateLightroom() }
    }

    func startLibraryTransfer(_ body: @escaping @MainActor (LibraryTransfer) async throws -> Void) {
        guard canTransferLibrary, let window else { return }
        transferringLibrary = true
        Task { @MainActor in
            defer { transferringLibrary = false }
            do {
                let flow = LibraryTransfer(editor: self, window: window)
                try await body(flow)
            } catch is CancellationError {
                return
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L10n.tr("libraryTransfer.error")
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }
}

@MainActor
final class LibraryTransfer {
    let editor: EditorWindowController
    let window: NSWindow
    var session: CatalogSession { editor.session }
    var ask: (String, String, [String]) -> Int = { title, detail, actions in
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        for action in actions { alert.addButton(withTitle: action) }
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    init(editor: EditorWindowController, window: NSWindow) {
        self.editor = editor
        self.window = window
    }

    static func lightroomPanel() -> (NSOpenPanel, NSButton) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "lrcat") ?? .data]
        panel.title = "Lightroom Classic"
        panel.message = L10n.tr("libraryTransfer.openLR")
        panel.prompt = L10n.tr("libraryTransfer.convert")
        let option = NSButton(checkboxWithTitle: L10n.tr("libraryTransfer.include"), target: nil, action: nil)
        option.state = .on
        option.setAccessibilityIdentifier("migration.includeAdjustments")
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 435, height: 92))
        option.frame = NSRect(x: 10, y: 65, width: 415, height: 22)
        let note = NSTextField(wrappingLabelWithString: L10n.tr("libraryTransfer.hint"))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.frame = NSRect(x: 28, y: 3, width: 395, height: 58)
        view.addSubview(option)
        view.addSubview(note)
        panel.accessoryView = view
        panel.isAccessoryViewDisclosed = true
        return (panel, option)
    }

    func migrateLightroom() async throws {
        let (panel, option) = Self.lightroomPanel()
        guard panel.runModal() == .OK, let source = panel.url else { return }
        let grant = FileAccess(source)
        defer { withExtendedLifetime(grant) {} }
        let enabled = option.state == .on
        let stage = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "." + LibraryLayout.packageExtension)
        let result = try await LibraryTransferProgress.run(in: window, title: L10n.tr("libraryTransfer.converting")) { tick in
            try LightroomMigration.convert(source, to: stage, includeAdjustments: enabled, progress: tick)
        }
        defer { try? FileManager.default.removeItem(at: stage) }
        var lines = [L10n.tr("libraryTransfer.converted", String(result.imported), String(result.stacks)),
                     enabled ? L10n.tr("libraryTransfer.adjusted", String(result.adjusted)) : L10n.tr("libraryTransfer.neutral")]
        if result.unavailable > 0 { lines.append(L10n.tr("libraryTransfer.offline", String(result.unavailable))) }
        if result.skipped > 0 { lines.append(L10n.tr("libraryTransfer.skipped", String(result.skipped))) }
        try await finishConversion(source: source, stage: stage, details: lines.joined(separator: "\n"))
    }

    func finishConversion(source: URL, stage: URL, details: String) async throws {
        if let active = session.libraryURL {
            switch ask(L10n.tr("libraryTransfer.mergeCurrent", active.lastPathComponent), details,
                       [L10n.tr("libraryTransfer.mergeInto"), L10n.tr("libraryTransfer.separate"), L10n.tr("libraryTransfer.cancel")]) {
            case 0:
                try await merge([active, stage], to: active, replacing: true)
                return
            case 1: break
            default: return
            }
        }
        let folder = source.deletingLastPathComponent()
        let destination: URL
        switch ask(L10n.tr("libraryTransfer.where"), details + "\n\n" + folder.path,
                   [L10n.tr("libraryTransfer.sameFolder"), L10n.tr("libraryTransfer.chooseFolder"), L10n.tr("libraryTransfer.cancel")]) {
        case 0:
            if FileManager.default.isWritableFile(atPath: folder.path) {
                destination = folder
            } else {
                destination = try chooseFolder(initial: folder, message: L10n.tr("libraryTransfer.permission"))
                guard LibraryMerge.canonical(destination) == LibraryMerge.canonical(folder) else {
                    throw CatalogError.fileOperationFailed(L10n.tr("libraryTransfer.chooseOriginalFolder"))
                }
            }
        case 1: destination = try chooseFolder(initial: folder, message: L10n.tr("libraryTransfer.folder"))
        default: return
        }
        let access = FileAccess(destination)
        defer { withExtendedLifetime(access) {} }
        let output = Self.newPackage(in: destination, name: source.deletingPathExtension().lastPathComponent)
        try await LibraryTransferProgress.run(in: window, title: L10n.tr("libraryTransfer.saving")) { tick in
            try LibraryMerge.publish(at: output) { staged in
                try tick(0, 1)
                try FileManager.default.copyItem(at: stage, to: staged)
                try tick(1, 1)
            }
        }
        try offerOpen(output, detail: "")
    }

    func chooseFolder(initial: URL?, message: String) throws -> URL {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = initial
        panel.message = message
        panel.prompt = L10n.tr("libraryTransfer.select")
        guard panel.runModal() == .OK, let url = panel.url else { throw CancellationError() }
        return url
    }

    static func newPackage(in folder: URL, name: String) -> URL {
        var n = 1
        while true {
            let suffix = n == 1 ? "" : " (\(n))"
            let url = folder.appendingPathComponent(name + suffix + "." + LibraryLayout.packageExtension, isDirectory: true)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }

    func saveCurrentEdits() throws {
        session.endToolSession()
        if let reason = session.lastPersistError { throw CatalogError.fileOperationFailed(reason) }
    }

    func merge(_ sources: [URL], to output: URL, replacing: Bool) async throws {
        let live = session.libraryURL
        let writesCurrent = replacing && live.map(LibraryMerge.canonical) == LibraryMerge.canonical(output)
        if sources.contains(where: { LibraryMerge.canonical($0) == live.map(LibraryMerge.canonical) }) {
            try saveCurrentEdits()
        }
        let plan = try await LibraryTransferProgress.run(in: window, title: L10n.tr("libraryTransfer.checking")) { tick in
            try LibraryMerge.prepare(sources: sources, replacing: replacing ? output : nil, progress: tick)
        }
        var details = [output.path, L10n.tr("libraryTransfer.counts", String(plan.addedCount), String(plan.duplicateCount))]
        if plan.conflictCount > 0 { details.append(L10n.tr("libraryTransfer.conflicts", String(plan.conflictCount))) }
        if replacing { details.append(L10n.tr("libraryTransfer.existing")) }
        guard ask(L10n.tr("libraryTransfer.confirm", output.lastPathComponent), details.joined(separator: "\n\n"),
                  [L10n.tr("libraryTransfer.confirmButton"), L10n.tr("libraryTransfer.cancel")]) == 0 else { return }
        guard session.libraryURL == live else { throw CatalogError.fileOperationFailed(L10n.tr("libraryTransfer.changed")) }
        let current = try writesCurrent ? session.catalogForTransfer() : nil
        let backup = try await LibraryTransferProgress.run(in: window, title: L10n.tr("libraryTransfer.merging")) { tick in
            try plan.commit(to: output, current: current, progress: tick)
        }
        var result: [String] = []
        if let name = plan.conflictAlbumName { result.append(L10n.tr("libraryTransfer.album", name)) }
        if let backup { result.append(L10n.tr("libraryTransfer.backup", backup.path)) }
        let detail = result.joined(separator: "\n\n")
        if writesCurrent {
            session.reload()
            session.reloadPresets()
            _ = ask(L10n.tr("libraryTransfer.merged", output.lastPathComponent), detail, [L10n.tr("libraryTransfer.done")])
        } else {
            try offerOpen(output, detail: detail)
        }
    }

    func offerOpen(_ url: URL, detail: String) throws {
        var messages = [url.path, detail].filter { !$0.isEmpty }
        do { try FileAccessStore.shared.rememberSelection(url) }
        catch { messages.append(L10n.tr("libraryTransfer.grantFailed", url.path)) }
        let other = L10n.tr(session.isOpen ? "libraryTransfer.keep" : "libraryTransfer.done")
        guard ask(L10n.tr("libraryTransfer.saved", url.lastPathComponent), messages.joined(separator: "\n\n"),
                  [L10n.tr("libraryTransfer.open"), other]) == 0 else { return }
        try saveCurrentEdits()
        try editor.openLibrary(at: url)
    }
}
