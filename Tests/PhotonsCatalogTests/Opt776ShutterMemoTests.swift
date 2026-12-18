import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 776 — `.shutter` criteria share one `SELECT DISTINCT m.shutter` scan per `constraints()` call.
final class Opt776ShutterMemoTests: XCTestCase {

    private static let distinctShutterSQL = """
        SELECT DISTINCT m.shutter FROM assets a
        JOIN asset_metadata m ON m.asset_id = a.id
        WHERE a.deleted = 0 AND m.shutter IS NOT NULL
        """

    private func makeTemporaryCatalog(_ label: String) throws -> (Catalog, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-opt776-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pkg = dir.appendingPathComponent("catalog.\(LibraryLayout.packageExtension)")
        let catalog = try Catalog.create(at: pkg)
        return (catalog, dir)
    }

    private func insertRoot(_ db: Database, dir: URL) throws {
        try db.execute(sql: """
            INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
            VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
            """, arguments: [dir.appendingPathComponent("src").path])
    }

    private func insertAsset(_ db: Database, id: String, shutter: String?, deleted: Int = 0) throws {
        try db.execute(sql: """
            INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                               content_hash, imported_at, deleted)
            VALUES(?, 'r1', ?, ?, 'dng', 'raw', 10, 0, ?, '2026-01-01T00:00:00Z', ?)
            """, arguments: [id, "\(id).dng", "\(id).dng", "hash-\(id)", deleted])
        if let shutter {
            try db.execute(sql: "INSERT INTO asset_metadata(asset_id, shutter) VALUES(?, ?)",
                           arguments: [id, shutter])
        }
    }

    /// Seed a small library with several shutter values, two raw spellings of `1/800`, a
    /// deleted asset, and an asset with no metadata row.
    private func seed(_ db: Database, dir: URL) throws {
        try insertRoot(db, dir: dir)
        let rows: [(String, String?)] = [
            ("a0", "55924/44739201"), // 1/800 (rational spelling)
            ("a1", "1/800"),          // 1/800 (plain spelling)
            ("a2", "1/500"),
            ("a3", "1/250"),
            ("a4", "1/125"),
            ("a5", "1/60"),
            ("a6", "1/30"),
            ("a7", "1/15"),
            ("a8", "1/8"),
            ("a9", "1/4000"),
            ("a10", "55924/44739201"), // second asset, rational 1/800
            ("a11", "1/125"),
            ("a12", nil),              // metadata row with NULL shutter
            ("a13", nil),              // no metadata row at all
        ]
        for (id, shutter) in rows {
            try insertAsset(db, id: id, shutter: shutter)
        }
        // Deleted asset must stay out of the DISTINCT scan and the result.
        try insertAsset(db, id: "del0", shutter: "1/500", deleted: 1)
    }

    private func filter(_ values: [String]) -> AssetFilter {
        AssetFilter(limit: 200_000, criteria: values.map {
            FilterCriterion(dimension: .shutter, value: $0)
        })
    }

    /// Reference for the pre-776 behaviour: run the DISTINCT query once per selected value,
    /// normalise the raw spellings, then fetch the matching assets for each value and union.
    private func legacyIDs(_ catalog: Catalog, values: [String]) throws -> Set<String> {
        try catalog.dbQueue.read { db in
            var ids = Set<String>()
            for v in values {
                let raws = try String.fetchAll(db, sql: Self.distinctShutterSQL)
                let matching = raws.filter { ShutterFormat.standard(from: $0) == v }
                guard !matching.isEmpty else { continue }
                let marks = Array(repeating: "?", count: matching.count).joined(separator: ", ")
                let found = try String.fetchAll(db, sql: """
                    SELECT a.id FROM assets a
                    JOIN asset_metadata m ON m.asset_id = a.id
                    WHERE a.deleted = 0 AND m.shutter IN (\(marks))
                    """, arguments: StatementArguments(matching))
                ids.formUnion(found)
            }
            return ids
        }
    }

    private final class Counter { var value = 0 }

    private func tracedAssets(_ catalog: Catalog, _ filter: AssetFilter) throws -> (ids: Set<String>, distinctScans: Int) {
        let counter = Counter()
        let ids: Set<String> = try catalog.dbQueue.read { db in
            db.trace(options: .statement) { event in
                if event.description.contains("SELECT DISTINCT m.shutter") {
                    counter.value += 1
                }
            }
            defer { db.trace(options: .statement, nil) }
            let (sql, args) = try Catalog.assetsQuery(filter, in: db)
            let assets = try Asset.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return Set(assets.map(\.id))
        }
        return (ids, counter.value)
    }

    // MARK: - Equivalence

    func testShutterSelectionsMatchLegacyReference() throws {
        let (catalog, dir) = try makeTemporaryCatalog("equiv")
        defer { try? FileManager.default.removeItem(at: dir) }
        try catalog.dbQueue.write { db in try seed(db, dir: dir) }

        let selections: [[String]] = [
            ["1/800"],
            ["1/800", "1/500", "1/125"],
            ["1/800", "1/500", "1/250", "1/125", "1/60"],
            ["1/800", "1/99999", "1/4000"],
            ["1/99999"],
        ]
        for selected in selections {
            let legacy = try legacyIDs(catalog, values: selected)
            let actual = Set(try catalog.assets(filter(selected)).map(\.id))
            XCTAssertEqual(actual, legacy, "mismatch for \(selected)")
        }

        // Both raw spellings of 1/800 are one shutter value.
        let one800 = Set(try catalog.assets(filter(["1/800"])).map(\.id))
        XCTAssertEqual(one800, ["a0", "a1", "a10"])
        // No matching shutter → empty set.
        XCTAssertTrue(try catalog.assets(filter(["1/99999"])).isEmpty)
    }

    func testShutterDistinctScanRunsOncePerConstraintsCall() throws {
        let (catalog, dir) = try makeTemporaryCatalog("queries")
        defer { try? FileManager.default.removeItem(at: dir) }
        try catalog.dbQueue.write { db in try seed(db, dir: dir) }

        for selected in [["1/500"], ["1/800", "1/500", "1/125"],
                         ["1/800", "1/500", "1/250", "1/125", "1/60"]] {
            let traced = try tracedAssets(catalog, filter(selected))
            XCTAssertEqual(traced.distinctScans, 1,
                           "expected one DISTINCT shutter scan for \(selected), got \(traced.distinctScans)")
            XCTAssertEqual(traced.ids, try legacyIDs(catalog, values: selected))
        }
    }

    // MARK: - Benchmark (PHOTONS_BENCH=1 gate)

    func testShutterMemoBenchmarkWhenEnabled() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else { return }
        let (catalog, dir) = try makeTemporaryCatalog("bench")
        defer { try? FileManager.default.removeItem(at: dir) }

        // ~200 distinct raw spellings so the main result fetch is small relative to the DISTINCT
        // scans being compared; the rational form shares the standard value `1/800`.
        var rawShutters = ["55924/44739201", "1/800", "1/500", "1/250", "1/125", "1/60"]
        rawShutters += (2...200).map { "\($0)s" }
        try catalog.dbQueue.write { db in
            try insertRoot(db, dir: dir)
            for i in 0..<10_000 {
                let raw = rawShutters[i % rawShutters.count]
                try insertAsset(db, id: "a\(i)", shutter: raw)
            }
        }

        let selected = ["1/800", "1/500", "1/250", "1/125", "1/60"]
        let filter = filter(selected)

        // The main query text/args are identical for old and new; compute once for the old path.
        let prepared: (sql: String, args: FilterSQL.Args) = try catalog.dbQueue.read { db in
            try Catalog.assetsQuery(filter, in: db)
        }

        func legacyRun() throws -> Set<String> {
            try catalog.dbQueue.read { db in
                var matchingByValue: [[String]] = []
                for v in selected {
                    let raws = try String.fetchAll(db, sql: Self.distinctShutterSQL)
                    matchingByValue.append(raws.filter { ShutterFormat.standard(from: $0) == v })
                }
                guard matchingByValue.allSatisfy({ !$0.isEmpty }) else { return [] }
                let assets = try Asset.fetchAll(db, sql: prepared.sql,
                                                arguments: StatementArguments(prepared.args))
                return Set(assets.map(\.id))
            }
        }

        func newRun() throws -> Set<String> {
            try catalog.dbQueue.read { db in
                let (sql, args) = try Catalog.assetsQuery(filter, in: db)
                let assets = try Asset.fetchAll(db, sql: sql, arguments: StatementArguments(args))
                return Set(assets.map(\.id))
            }
        }

        // Warm up and sanity-check equivalence.
        let legacyIDs = try legacyRun()
        let newIDs = try newRun()
        XCTAssertEqual(newIDs, legacyIDs)
        XCTAssertFalse(newIDs.isEmpty)
        _ = try legacyRun()
        _ = try newRun()

        let runs = 7
        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        for i in 0..<runs {
            if i % 2 == 0 {
                let t0 = CFAbsoluteTimeGetCurrent()
                _ = try legacyRun()
                let t1 = CFAbsoluteTimeGetCurrent()
                _ = try newRun()
                let t2 = CFAbsoluteTimeGetCurrent()
                oldTimes.append((t1 - t0) * 1000)
                newTimes.append((t2 - t1) * 1000)
            } else {
                let t0 = CFAbsoluteTimeGetCurrent()
                _ = try newRun()
                let t1 = CFAbsoluteTimeGetCurrent()
                _ = try legacyRun()
                let t2 = CFAbsoluteTimeGetCurrent()
                newTimes.append((t1 - t0) * 1000)
                oldTimes.append((t2 - t1) * 1000)
            }
        }
        let oldMedian = oldTimes.sorted()[runs / 2]
        let newMedian = newTimes.sorted()[runs / 2]
        print(String(format: "OPT776_BENCH shutter5(10k assets, median of %d) old=%.3fms new=%.3fms",
                     runs, oldMedian, newMedian))
        XCTAssertGreaterThan(oldMedian, 0)
        XCTAssertGreaterThan(newMedian, 0)
        XCTAssertLessThan(newMedian, oldMedian,
                          "one DISTINCT scan per constraints() must beat one per selected value")
    }
}
