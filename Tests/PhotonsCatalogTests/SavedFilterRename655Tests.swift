import XCTest
import Foundation
@testable import PhotonsCatalog

/// 655 — saved filter rename semantics in `Catalog`.
final class SavedFilterRename655Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-saved-filter-rename-655-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func newCatalog() throws -> Catalog {
        let pkg = workDir.appendingPathComponent("Rename.\(LibraryLayout.packageExtension)")
        return try Catalog.create(at: pkg)
    }

    func testCatalogRenameSemantics() throws {
        let catalog = try newCatalog()
        let night = try catalog.saveNamedFilter(name: "夜景", filterJSON: "{\"a\":1}")
        let portrait = try catalog.saveNamedFilter(name: "人像", filterJSON: "{\"b\":2}")

        let renamed = try catalog.renameNamedFilter(from: "夜景", to: "  四星夜景 ")
        XCTAssertEqual(renamed?.name, "四星夜景")
        XCTAssertEqual(renamed?.id, night.id)
        XCTAssertEqual(renamed?.filterJSON, "{\"a\":1}")
        XCTAssertEqual(renamed?.createdAt, night.createdAt)

        let names = try catalog.savedFilters().map(\.name)
        XCTAssertTrue(names.contains("四星夜景"))
        XCTAssertFalse(names.contains("夜景"))
        XCTAssertTrue(names.contains("人像"))

        XCTAssertNil(try catalog.renameNamedFilter(from: "不存在", to: "x"))

        XCTAssertThrowsError(try catalog.renameNamedFilter(from: "四星夜景", to: "人像")) { error in
            XCTAssertEqual(error as? SavedFilterError, .duplicateName)
        }
        XCTAssertEqual(try catalog.savedFilters().first(where: { $0.id == portrait.id })?.name, "人像")

        // Case-insensitive duplicate guard and same-row case change.
        let upper = try catalog.saveNamedFilter(name: "REN", filterJSON: "{\"r\":1}")
        let other = try catalog.saveNamedFilter(name: "其他", filterJSON: "{\"o\":1}")
        XCTAssertThrowsError(try catalog.renameNamedFilter(from: "其他", to: "ren")) { error in
            XCTAssertEqual(error as? SavedFilterError, .duplicateName)
        }
        XCTAssertEqual(try catalog.savedFilters().first(where: { $0.id == other.id })?.name, "其他")

        let caseChanged = try catalog.renameNamedFilter(from: "REN", to: " ren ")
        XCTAssertEqual(caseChanged?.id, upper.id)
        XCTAssertEqual(caseChanged?.name, "ren")
        XCTAssertEqual(caseChanged?.filterJSON, "{\"r\":1}")

        // Same spelling (case-insensitively same row) succeeds and keeps the name.
        let same = try catalog.renameNamedFilter(from: "四星夜景", to: "四星夜景")
        XCTAssertEqual(same?.id, night.id)
        XCTAssertEqual(same?.name, "四星夜景")

        XCTAssertThrowsError(try catalog.renameNamedFilter(from: "四星夜景", to: "   ")) { error in
            XCTAssertEqual(error as? SavedFilterError, .emptyName)
        }
        XCTAssertEqual(try catalog.savedFilters().first(where: { $0.id == night.id })?.name, "四星夜景")
    }
}
