import XCTest
import Foundation
@testable import PhotonsCatalog

/// 687 — `Catalog.savedFilter(named:)` NOCASE + trim lookup.
final class SavedFilterLookup687Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-saved-filter-687-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    func testLookupTrimmedCaseInsensitive() throws {
        let pkg = workDir.appendingPathComponent("Lookup.\(LibraryLayout.packageExtension)")
        let catalog = try Catalog.create(at: pkg)
        try catalog.saveNamedFilter(name: "Night", filterJSON: "{\"a\":1}")
        try catalog.saveNamedFilter(name: "四星旅行", filterJSON: "{}")

        let night = try catalog.savedFilter(named: "night")
        XCTAssertEqual(night?.name, "Night")
        XCTAssertEqual(night?.filterJSON, "{\"a\":1}")

        let trimmed = try catalog.savedFilter(named: "  NIGHT \n")
        XCTAssertEqual(trimmed?.name, "Night")
        XCTAssertEqual(trimmed?.id, night?.id)

        let chinese = try catalog.savedFilter(named: "四星旅行")
        XCTAssertEqual(chinese?.name, "四星旅行")
        XCTAssertEqual(chinese?.filterJSON, "{}")

        XCTAssertNil(try catalog.savedFilter(named: ""))
        XCTAssertNil(try catalog.savedFilter(named: "   "))
        XCTAssertNil(try catalog.savedFilter(named: "nope"))

        let all = try catalog.savedFilters()
        for (query, expectedName) in [("night", "Night"), ("四星旅行", "四星旅行")] {
            let hit = try XCTUnwrap(try catalog.savedFilter(named: query))
            let row = try XCTUnwrap(all.first(where: { $0.name == expectedName }))
            XCTAssertEqual(hit.id, row.id)
            XCTAssertEqual(hit.filterJSON, row.filterJSON)
        }
    }
}
