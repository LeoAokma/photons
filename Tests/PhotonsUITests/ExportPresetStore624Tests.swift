import XCTest
import PhotonsExport
@testable import PhotonsUI

/// 624 — presets are located by their real file (stable id / display name from the file), so a
/// hand-dropped `My Web.json` is visible and selectable, and a broken file is recorded instead of
/// pretending to be a valid preset.
@MainActor
final class ExportPresetStore624Tests: XCTestCase {

    private var scratch: URL!
    private var draftStore: MemoryDraftStore!

    final class MemoryDraftStore: ExportDraftPersistence.Store {
        var values: [String: Data] = [:]
        func exportDraftData(forKey key: String) -> Data? { values[key] }
        func setExportDraftData(_ data: Data?, forKey key: String) {
            if let data { values[key] = data } else { values.removeValue(forKey: key) }
        }
    }

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-preset-store-624-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        draftStore = MemoryDraftStore()
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func write(_ preset: ExportPreset, fileName: String) throws {
        let data = try preset.data()
        try data.write(to: scratch.appendingPathComponent(fileName), options: .atomic)
    }

    private func jsonFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
    }

    func testDropInPresetIsListedLoadedByNameAndDeleted() throws {
        try write(ExportPreset(name: "My Web", format: .jpeg), fileName: "My Web.json")
        let store = ExportPresetStore(directory: scratch)
        store.refresh()

        XCTAssertTrue(store.names.contains("My Web"))
        let entry = store.entries.first(where: { $0.id == "My Web" })
        XCTAssertEqual(entry?.isReadable, true)
        XCTAssertEqual(entry?.displayName, "My Web")
        XCTAssertEqual(entry?.url.lastPathComponent, "My Web.json")

        let loaded = try store.load(named: "My Web")
        XCTAssertEqual(loaded.name, "My Web")
        XCTAssertEqual(loaded.format, .jpeg)

        let byID = try store.load(id: "My Web")
        XCTAssertEqual(byID.name, "My Web")
        XCTAssertTrue(store.exists(named: "My Web"))

        try store.delete(named: "My Web")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: scratch.appendingPathComponent("My Web.json").path))
        XCTAssertFalse(store.names.contains("My Web"))
    }

    func testBrokenJSONIsRecordedAsUnreadableAndExcludedFromNames() throws {
        let broken = scratch.appendingPathComponent("broken.json")
        try Data("not json at all".utf8).write(to: broken, options: .atomic)

        let store = ExportPresetStore(directory: scratch)
        store.refresh()

        XCTAssertFalse(store.names.contains("broken"))
        XCTAssertFalse(store.entries.first(where: { $0.id == "broken" })?.isReadable ?? true)
        let bad = store.unreadable.first(where: { $0.fileName == "broken.json" })
        XCTAssertNotNil(bad)
        XCTAssertFalse((bad?.reason ?? "").isEmpty)
        XCTAssertEqual(bad?.id, "broken")
    }

    func testSaveWithSameDisplayNameOverwritesTheExistingFile() throws {
        try write(ExportPreset(name: "My Web", format: .jpeg), fileName: "My Web.json")
        let store = ExportPresetStore(directory: scratch)
        store.refresh()

        try store.save(ExportPreset(name: "x", format: .png), named: "My Web")

        let files = try jsonFiles()
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files.first?.lastPathComponent, "My Web.json")
        XCTAssertEqual(try store.load(named: "My Web").format, .png)
    }

    func testSheetModelLoadsDropInPresetByName() throws {
        try write(ExportPreset(name: "My Web", format: .jpeg), fileName: "My Web.json")
        let store = ExportPresetStore(directory: scratch)
        store.refresh()
        let model = ExportSheetModel(presetStore: store, draftStore: draftStore)

        model.refreshPresets()
        model.loadPreset(named: "My Web")

        XCTAssertEqual(model.preset.name, "My Web")
        XCTAssertNil(model.presetError)
        XCTAssertEqual(model.preset.format, .jpeg)
    }
}
