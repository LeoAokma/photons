import XCTest
import PhotonsCatalog
@testable import PhotonsUI

/// 655 — `CatalogSession.renameSavedFilter` (NOCASE lookup, no-library error).
@MainActor
final class SavedFilterRenameSession655Tests: XCTestCase {

    private var tmp: URL!
    private var store: MemoryStore!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("photons-rename-655-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        store = MemoryStore()
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: tmp)
    }

    final class MemoryStore: FilterPersistence.Store {
        var storage: [String: String] = [:]
        func storedFilterJSON(forKey key: String) -> String? { storage[key] }
        func storeFilterJSON(_ json: String, forKey key: String) { storage[key] = json }
        func removeFilterJSON(forKey key: String) { storage[key] = nil }
    }

    func testSessionRename() throws {
        let url = tmp.appendingPathComponent("Rename655", isDirectory: true)
        _ = try Catalog.create(at: url)
        let session = CatalogSession(filterStore: store, remembersRecentLibrary: false)
        try session.open(url)

        let filter = CatalogFilter(slots: [
            FilterSlot(dimension: .rating, values: ["4"]),
            FilterSlot(dimension: .keyword, values: ["夜景"]),
        ])
        session.applyFilter(filter)
        try session.saveCurrentFilter(named: "A")

        XCTAssertTrue(try session.renameSavedFilter(from: "a", to: "B"))
        XCTAssertEqual(session.savedFilterNames(), ["B"])

        session.applyFilter(.none)
        XCTAssertTrue(try session.applySavedFilter(named: "B"))
        XCTAssertEqual(session.filter, filter)
        XCTAssertNotEqual(session.filter, .none)

        XCTAssertFalse(try session.renameSavedFilter(from: "A", to: "C"))
        XCTAssertEqual(session.savedFilterNames(), ["B"])

        let unopened = CatalogSession(filterStore: store, remembersRecentLibrary: false)
        XCTAssertThrowsError(try unopened.renameSavedFilter(from: "A", to: "C")) { error in
            XCTAssertEqual(error as? SavedFilterSessionError, .noLibrary)
        }
    }
}
