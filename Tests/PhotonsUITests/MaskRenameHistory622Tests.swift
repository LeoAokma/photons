import XCTest
import GRDB
import PhotonsCore
import PhotonsCatalog
@testable import PhotonsCatalog
@testable import PhotonsUI

/// 622 — renaming a mask is document metadata: no render, no history row, ⌘Z does not spend a step
/// on the name. The snapshot is rewritten in place and the document is still persisted.
@MainActor
final class MaskRenameHistory622Tests: XCTestCase {

    private var workDir: URL!
    private var packageURL: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-maskrename622-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        packageURL = workDir.appendingPathComponent("M.\\(LibraryLayout.packageExtension)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    @discardableResult
    private func insertAsset(_ catalog: Catalog, name: String, edit: EditModel) throws -> String {
        let rootDir = workDir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let root = try catalog.ensureRoot(for: rootDir, mode: .reference)
        let blob = try Catalog.encode(edit)
        let asset = Asset(sourceRootId: root.id,
                          relPath: name,
                          filename: name,
                          ext: "dng",
                          kind: .raw,
                          size: 1024, mtime: 0,
                          contentHash: UUID().uuidString,
                          width: 4000,
                          height: 3000,
                          developJson: blob)
        try catalog.dbQueue.write { db in
            try asset.insert(db)
            try AssetHistory(assetId: asset.id, seq: 1, developJson: blob,
                             label: "import", createdAt: ISO8601.now()).insert(db)
        }
        return asset.id
    }

    private func makeSession() throws -> (CatalogSession, Catalog, String) {
        let setup = try Catalog.create(at: packageURL)
        let id = try insertAsset(setup, name: "A.dng", edit: .neutral)
        let catalog = try Catalog.open(at: packageURL)
        let session = CatalogSession()
        try session.open(packageURL)
        session.selectOnly(id)
        XCTAssertEqual(session.loadedEditAssetID, id)
        return (session, catalog, id)
    }

    func testMaskRenameIsMetadataOnlyAndDoesNotAddAHistoryRow() throws {
        let (session, catalog, id) = try makeSession()
        let mask = try XCTUnwrap(session.addMask(kind: .radialGradient))
        let depth = session.history.count
        let material = session.edit.maskSelectionMaterial

        XCTAssertTrue(session.renameMask(mask.id, to: "高光主体"))
        XCTAssertEqual(session.history.count, depth, "622: 改名不压历史行")
        XCTAssertEqual(session.edit.masks.first?.name, "高光主体")
        XCTAssertEqual(session.history.current?.masks.first?.name, "高光主体",
                       "622: 当前快照也被原地改写，saveDevelop 的 history.current == edit 才成立")
        XCTAssertEqual(session.edit.maskSelectionMaterial, material, "622: 名字不在键材质里")

        XCTAssertEqual(try catalog.develop(forAsset: id).masks.first?.name, "高光主体",
                       "622: 改名仍落盘")

        let reopened = CatalogSession()
        try reopened.open(packageURL)
        reopened.selectOnly(id)
        XCTAssertEqual(reopened.edit.masks.first?.name, "高光主体",
                       "622: 重新打开库读回的名字也是“高光主体”")

        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.edit.masks.isEmpty,
                      "622: ⌘Z 撤掉的是改名之前那步（新建蒙版），不是名字本身")
    }
}
