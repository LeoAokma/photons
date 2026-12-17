import XCTest
import PhotonsCatalog
@testable import PhotonsUI

/// 648 — 保存筛选接进 `CatalogSession`：JSON helper + save/apply/names/delete.
@MainActor
final class SavedFilterSession648Tests: XCTestCase {

    private var tmp: URL!
    private var store: MemoryStore!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("photons-648-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        store = MemoryStore()
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: tmp)
    }

    /// In-memory defaults slice (same shape as existing `FilterPersistence` fixtures).
    final class MemoryStore: FilterPersistence.Store {
        var storage: [String: String] = [:]
        func storedFilterJSON(forKey key: String) -> String? { storage[key] }
        func storeFilterJSON(_ json: String, forKey key: String) { storage[key] = json }
        func removeFilterJSON(forKey key: String) { storage[key] = nil }
    }

    private func makeLibrary(_ name: String = "Saved648") throws -> URL {
        let url = tmp.appendingPathComponent(name, isDirectory: true)
        _ = try Catalog.create(at: url)
        return url
    }

    func testStoredJSONRoundTripAndLossyRules() throws {
        let filter = CatalogFilter(slots: [
            FilterSlot(dimension: .rating, values: ["4", "5"]),
            FilterSlot(dimension: .keyword, values: ["旅行"]),
        ])
        let json = try XCTUnwrap(FilterPersistence.storedJSON(from: filter))
        XCTAssertEqual(FilterPersistence.filter(fromStoredJSON: json), filter)
        XCTAssertEqual(FilterPersistence.storedJSON(from: filter), json, "确定性：两次相同")
        XCTAssertTrue(json.contains("\"slots\""))
        XCTAssertTrue(json.contains("\"version\":1"))

        XCTAssertNil(FilterPersistence.filter(fromStoredJSON: "{"))
        XCTAssertNil(FilterPersistence.filter(fromStoredJSON: #"{"version":2,"slots":[{"dimension":"rating","values":["4"]}]}"#))

        let seven = FilterPersistence.StoredFilter(slots: [
            .init(dimension: "rating", values: ["4"]),
            .init(dimension: "flag", values: ["pick"]),
            .init(dimension: "camera", values: ["leica|sl3"]),
            .init(dimension: "lens", values: ["x"]),
            .init(dimension: "ext", values: ["dng"]),
            .init(dimension: "iso", values: ["100"]),
            .init(dimension: "focal", values: ["50"]),
        ])
        let truncatedJSON = try XCTUnwrap(FilterPersistence.encoded(seven))
        let truncated = try XCTUnwrap(FilterPersistence.filter(fromStoredJSON: truncatedJSON))
        XCTAssertEqual(truncated.slots.count, CatalogFilter.slotCapacity)

        let lossy = FilterPersistence.StoredFilter(slots: [
            .init(dimension: "rating", values: ["5"]),
            .init(dimension: "galaxy", values: ["m31"]),
            .init(dimension: "flag", values: ["pick"]),
            .init(dimension: "rating", values: ["1"]),
        ])
        let lossyJSON = try XCTUnwrap(FilterPersistence.encoded(lossy))
        let decoded = try XCTUnwrap(FilterPersistence.filter(fromStoredJSON: lossyJSON))
        XCTAssertEqual(decoded.slots.map(\.dimension), [.rating, .flag])
        XCTAssertEqual(decoded.slots.map(\.values), [["5"], ["pick"]], "重复维度保留首个")
    }

    func testSessionSaveApplyDeleteRoundTrip() throws {
        let library = try makeLibrary()
        let session = CatalogSession(filterStore: store, remembersRecentLibrary: false)
        try session.open(library)

        let original = CatalogFilter(slots: [
            FilterSlot(dimension: .rating, values: ["4"]),
            FilterSlot(dimension: .keyword, values: ["夜景"]),
        ])
        session.applyFilter(original)
        let saved = try session.saveCurrentFilter(named: "四星夜景")
        XCTAssertEqual(saved.name, "四星夜景")
        XCTAssertEqual(session.savedFilterNames(), ["四星夜景"])

        session.applyFilter(.none)
        XCTAssertEqual(session.filter, .none)
        XCTAssertTrue(try session.applySavedFilter(named: "四星夜景"))
        XCTAssertEqual(session.filter, original, "槽顺序与值一致")

        try session.saveCurrentFilter(named: "四星夜景 ")
        XCTAssertEqual(session.savedFilterNames(), ["四星夜景"], "大小写/空白变体 upsert 不增行")

        XCTAssertTrue(try session.deleteSavedFilter(named: "四星夜景"))
        XCTAssertTrue(session.savedFilterNames().isEmpty)
        XCTAssertFalse(try session.deleteSavedFilter(named: "四星夜景"))

        let beforeMissing = session.filter
        XCTAssertFalse(try session.applySavedFilter(named: "不存在"))
        XCTAssertEqual(session.filter, beforeMissing)
    }

    func testNoLibraryErrors() throws {
        let session = CatalogSession(filterStore: store, remembersRecentLibrary: false)
        XCTAssertEqual(session.savedFilterNames(), [])

        XCTAssertThrowsError(try session.saveCurrentFilter(named: "x")) { error in
            XCTAssertEqual(error as? SavedFilterSessionError, .noLibrary)
        }
        XCTAssertThrowsError(try session.deleteSavedFilter(named: "x")) { error in
            XCTAssertEqual(error as? SavedFilterSessionError, .noLibrary)
        }
        XCTAssertFalse(try session.applySavedFilter(named: "x"))
    }
}
