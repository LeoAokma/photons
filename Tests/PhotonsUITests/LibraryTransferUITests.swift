import AppKit
import XCTest
import PhotonsCatalog
import PhotonsCore
import PhotonsExport
import PhotonsLocalization
@testable import PhotonsUI

final class LibraryTransferUITests: XCTestCase {
    @MainActor
    func testMenuAndLightroomOptionsWorkWithNoLibrary() throws {
        _ = NSApplication.shared
        let menu = MainMenu.build()
        let file = try XCTUnwrap(menu.items.compactMap(\.submenu).first {
            $0.items.contains { $0.action == #selector(EditorWindowController.openLibraryAction(_:)) }
        })
        let item = try XCTUnwrap(file.items.compactMap(\.submenu).flatMap(\.items).first {
            $0.action == #selector(EditorWindowController.migrateLightroomAction(_:))
        })
        let editor = EditorWindowController()
        XCTAssertEqual(item.title, "Lightroom…")
        XCTAssertTrue(editor.validateMenuItem(item))
        editor.transferringLibrary = true
        XCTAssertFalse(editor.validateMenuItem(item))
        let (panel, option) = LibraryTransfer.lightroomPanel()
        XCTAssertFalse(panel.canChooseDirectories)
        XCTAssertFalse(panel.allowsMultipleSelection)
        XCTAssertTrue(panel.allowedContentTypes.contains { $0.preferredFilenameExtension == "lrcat" })
        XCTAssertEqual(option.state, .on)
        XCTAssertTrue(panel.isAccessoryViewDisclosed)
        option.performClick(nil)
        XCTAssertEqual(option.state, .off)
    }

    @MainActor
    func testSeparateKeepsCurrentLibraryAndUsesUniqueName() async throws {
        let (flow, folder, active, stage) = try fixture()
        let previous = folder.appendingPathComponent("Travel.photonslibrary")
        _ = try Catalog.create(at: previous)
        var answers = [1, 0, 1]
        flow.ask = { _, _, _ in answers.isEmpty ? -1 : answers.removeFirst() }
        try await flow.finishConversion(source: folder.appendingPathComponent("Travel.lrcat"), stage: stage, details: "")
        XCTAssertTrue(answers.isEmpty)
        XCTAssertEqual(flow.session.libraryURL?.path, active.path)
        XCTAssertNil(flow.window.attachedSheet)
        let saved = try Catalog.open(at: folder.appendingPathComponent("Travel (2).photonslibrary"))
        XCTAssertNotNil(try saved.album(named: "Incoming"))
        XCTAssertTrue(flow.session.albums.isEmpty)
        XCTAssertTrue(try Catalog.open(at: previous).albums().isEmpty)
    }

    @MainActor
    func testMergeUsesOnlyTemporaryLiveLibraryAndSkipsDestinationQuestion() async throws {
        let (flow, folder, active, stage) = try fixture()
        var answers = [0, 0, 0]
        flow.ask = { _, _, _ in answers.isEmpty ? -1 : answers.removeFirst() }
        try await flow.finishConversion(source: folder.appendingPathComponent("Travel.lrcat"), stage: stage, details: "")
        XCTAssertTrue(answers.isEmpty)
        XCTAssertEqual(flow.session.libraryURL?.path, active.path)
        XCTAssertTrue(flow.session.albums.contains { $0.name == "Incoming" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Travel.photonslibrary").path))
        XCTAssertNil(flow.window.attachedSheet)
    }

    @MainActor
    func testCancelAndOpenSeparateLibrary() async throws {
        let (flow, folder, active, stage) = try fixture()
        let source = folder.appendingPathComponent("Travel.lrcat")
        let result = folder.appendingPathComponent("Travel.photonslibrary")
        var answers = [1, 2]
        flow.ask = { _, _, _ in answers.isEmpty ? -1 : answers.removeFirst() }
        try await flow.finishConversion(source: source, stage: stage, details: "")
        XCTAssertEqual(flow.session.libraryURL?.path, active.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path))
        answers = [1, 0, 0]
        try await flow.finishConversion(source: source, stage: stage, details: "")
        XCTAssertEqual(flow.session.libraryURL?.path, result.path)
        XCTAssertTrue(flow.session.albums.contains { $0.name == "Incoming" })
        XCTAssertTrue(try Catalog.open(at: active).albums().isEmpty)
    }

    @MainActor
    func testMergeOffersNewOrExactSameNamedSources() throws {
        _ = NSApplication.shared
        let menu = MainMenu.build()
        let item = try XCTUnwrap(menu.items.compactMap(\.submenu).flatMap(\.items).first {
            $0.action == #selector(EditorWindowController.mergeLibrariesAction(_:))
        })
        let editor = EditorWindowController()
        XCTAssertTrue(editor.validateMenuItem(item))
        let panel = LibraryTransfer.inputPanel(adding: false)
        XCTAssertTrue(panel.canChooseDirectories && panel.allowsMultipleSelection)
        let sources = ["/photos/A/Travel.photonslibrary", "/photos/B/Travel.photonslibrary"].map { URL(fileURLWithPath: $0) }
        let options = LibraryTransfer.destinations(sources)
        XCTAssertNil(options.selectedItem?.representedObject)
        for (i, url) in sources.enumerated() {
            options.selectItem(withTag: i + 1)
            XCTAssertEqual(options.selectedItem?.representedObject as? URL, url)
        }
        XCTAssertThrowsError(try LibraryTransfer.mergedOutput(in: sources[0], named: "New"))
        XCTAssertThrowsError(try LibraryTransfer.mergedOutput(in: FileManager.default.temporaryDirectory, named: "../Other"))
        XCTAssertEqual(try LibraryTransfer.mergedOutput(in: FileManager.default.temporaryDirectory, named: "New.photonslibrary").pathExtension, "photonslibrary")
    }

    @MainActor
    func testAbortAtPreflightDoesNotPublish() async throws {
        let (flow, folder, active, stage) = try fixture()
        let output = folder.appendingPathComponent("Combined.photonslibrary")
        flow.ask = { _, detail, _ in
            XCTAssertTrue(detail.contains(output.path))
            return 1
        }
        try await flow.merge([active, stage], to: output, replacing: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertTrue(flow.session.albums.isEmpty)
        XCTAssertNil(flow.window.attachedSheet)
    }

    @MainActor
    func testConflictWarningAlbumAndExportPreserveBothEdits() async throws {
        let (flow, folder, active, stage) = try fixture()
        let file = folder.appendingPathComponent("photo.png")
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try bytes.write(to: file)
        for (url, ev) in [(active, -1.0), (stage, 1.0)] {
            let catalog = try Catalog.open(at: url)
            _ = try ImportService(catalog: catalog).run(sources: [file], options: ImportOptions())
            var edit = EditModel.neutral
            edit.light.exposure = ev
            try catalog.appendDevelop(edit, label: "Exposure", forAsset: XCTUnwrap(catalog.assets().first).id)
        }
        flow.session.reload()
        var warned = false
        flow.ask = { _, detail, buttons in
            if buttons.count == 2 {
                warned = detail.contains(L10n.tr("libraryTransfer.conflicts", "1"))
            }
            return 0
        }
        try await flow.merge([active, stage], to: active, replacing: true)
        XCTAssertTrue(warned)
        let album = try XCTUnwrap(flow.session.albums.first { $0.name == L10n.tr("libraryTransfer.versions") })
        flow.session.selectAlbum(album.id)
        let items = flow.session.exportItems(for: flow.session.assets)
        XCTAssertEqual(items.compactMap { $0.edit?.light.exposure }.sorted(), [-1, 1])
        let report = BatchExporter.run(items: items, preset: ExportPreset(format: .jpeg, conflict: .overwrite),
                                       outputDirectory: folder) { item, _ in
            let level: Float16 = (item.edit?.light.exposure ?? 0) > 0 ? 1 : 0.2
            return DisplayImage(width: 20, height: 16, rgba: Array(repeating: level, count: 20*16*4),
                                primaries: .displayP3, bitDepth: 8)
        }
        let urls = report.written.compactMap(\.fileURL)
        XCTAssertEqual(Set(urls).count, 2)
        XCTAssertEqual(Set(try urls.map { try Data(contentsOf: $0) }).count, 2)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    @MainActor
    private func fixture() throws -> (LibraryTransfer, URL, URL, URL) {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let active = folder.appendingPathComponent("Active.photonslibrary")
        let stage = folder.appendingPathComponent("Converted.photonslibrary")
        _ = try Catalog.create(at: active)
        let temporary = try Catalog.create(at: stage)
        _ = try temporary.createAlbum(named: "Incoming")
        try temporary.dbQueue.close()
        let editor = EditorWindowController()
        editor.session.remembersRecentLibrary = false
        try editor.openLibrary(at: active)
        return (LibraryTransfer(editor: editor, window: try XCTUnwrap(editor.window)), folder, active, stage)
    }
}
