import XCTest
import AppKit
import GRDB
import PhotonsCatalog
import PhotonsCore
import PhotonsLocalization
@testable import PhotonsCatalog
@testable import PhotonsUI

/// §618 — `recordCapabilities` rebuilding `DocumentFacts` must not drop `denoisedProduct`.
///
/// The open path carries the denoise marker (§561), so the marked real file opens as `"8"`. The first
/// frame's capability read-back then rebuilds the session's cached facts; if that rebuild forgets
/// `denoisedProduct`, a later 解码偏好 change re-resolves the document as bare `"9"` even though the
/// pixels come from the classic family. Reverse gate: drop `denoisedProduct:` from the rebuild in
/// `CatalogSession.recordCapabilities` and the post-change assertions answer `"9"`.
@MainActor
final class DenoisedFactsRebuild618Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-618-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private static func boston(_ name: String) -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop/boston/\(name)")
    }

    func testCapabilityRebuildKeepsTheDenoiseMarkerAcrossPreferenceChanges() throws {
        let denoised = Self.boston("L1030946-denoised.dng")
        guard FileManager.default.isReadableFile(atPath: denoised.path) else {
            throw XCTSkip("需要 ~/Desktop/boston/L1030946-denoised.dng")
        }

        let saved = AppPreferences.store.object(forKey: DecoderVersionPreference.settingDefaultsKey)
        defer {
            if let saved {
                AppPreferences.store.set(saved, forKey: DecoderVersionPreference.settingDefaultsKey)
            } else {
                AppPreferences.store.removeObject(forKey: DecoderVersionPreference.settingDefaultsKey)
            }
        }

        let library = try openLibrary(importing: denoised)
        defer { library.cleanUp() }
        let session = library.session

        XCTAssertEqual(session.edit.resolvedDecoderVersion, "8",
                       "文件名带 denoise ⇒ 打开路径选 8")

        // 首帧回读：recordCapabilities 会用这一帧的 available 列表重建缓存的 DocumentFacts。
        session.recordCapabilities(DecoderCapabilities(
            requestedVersion: "8", effectiveVersion: "8", defaultVersion: "8",
            supportedVersions: ["9", "9.dng", "8", "8.dng"]))

        DecoderVersionPreference.setSetting(.preferV9)
        pumpMain(0.1)
        XCTAssertEqual(session.edit.resolvedDecoderVersion, "8",
                       "首帧重建 facts 后切到 优先 v9：降噪产物仍走 8")

        DecoderVersionPreference.setSetting(.auto)
        pumpMain(0.1)
        XCTAssertEqual(session.edit.resolvedDecoderVersion, "8",
                       "首帧重建 facts 后切回 自动：降噪产物仍走 8，不许变 9")
    }

    private func pumpMain(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    // MARK: - library fixture

    private final class MemoryStore: FilterPersistence.Store, PhotoSortPreferences.Store {
        var filters: [String: String] = [:]
        var sort: [String: String] = [:]
        func storedFilterJSON(forKey key: String) -> String? { filters[key] }
        func storeFilterJSON(_ json: String, forKey key: String) { filters[key] = json }
        func removeFilterJSON(forKey key: String) { filters.removeValue(forKey: key) }
        func sortOrderRaw(forKey key: String) -> String? { sort[key] }
        func storeSortOrderRaw(_ raw: String?, forKey key: String) { sort[key] = raw }
    }

    private struct Library {
        let catalog: Catalog
        let session: CatalogSession
        let assetID: String
        let workDir: URL

        func cleanUp() { try? FileManager.default.removeItem(at: workDir) }
    }

    /// A fresh library that imports the given real file by **reference** (no 67 MB copy), then opens
    /// it and selects it — the same shape 561 uses for its library fixture.
    private func openLibrary(importing file: URL) throws -> Library {
        let root = workDir.appendingPathComponent("lib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let package = root.appendingPathComponent("L.\(LibraryLayout.packageExtension)",
                                                  isDirectory: true)
        let catalog = try Catalog.create(at: package)
        let summary = try ImportService(catalog: catalog).run(
            sources: [file], options: ImportOptions(mode: .reference))
        let assetID = try XCTUnwrap(summary.addedAssetIDs.first,
                                    "导入失败：added=\(summary.added) failed=\(summary.failed)")

        let store = MemoryStore()
        let session = CatalogSession(filterStore: store, sortPreferenceStore: store,
                                     remembersRecentLibrary: false)
        try session.open(package)
        session.setSortOrder(.newestFirst)
        session.selectOnly(assetID)
        return Library(catalog: catalog, session: session, assetID: assetID, workDir: root)
    }
}
