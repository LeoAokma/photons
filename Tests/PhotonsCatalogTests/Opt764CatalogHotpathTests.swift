import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 764 — MetadataReader formatter 复用 + keywordCounts COUNT(*)，验证语义等价、并发与性能。
final class Opt764CatalogHotpathTests: XCTestCase {

    // MARK: - Legacy reference implementations (逐次新建 formatter)

    private func legacyParseISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    private func legacyTimeZone(_ s: String) -> TimeZone? {
        if s == "Z" { return TimeZone(secondsFromGMT: 0) }
        guard s.count == 6, let sign = s.first, sign == "+" || sign == "-" else { return nil }
        let parts = s.dropFirst().split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return TimeZone(secondsFromGMT: (h * 3600 + m * 60) * (sign == "-" ? -1 : 1))
    }

    private func legacyParseEXIF(_ s: String, offsetString: String?) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        f.timeZone = offsetString.flatMap { legacyTimeZone($0) } ?? TimeZone.current
        return f.date(from: s)
    }

    private func legacyLocalDateString(_ date: Date, in zone: TimeZone?) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = zone ?? TimeZone.current
        return f.string(from: date)
    }

    // MARK: - Date equivalence

    func testDateParsingMatchesLegacyImplementation() throws {
        let isoInputs = [
            "2026-03-07T12:34:56Z",
            "2026-03-07T12:34:56.789Z",
            "2026-03-07T12:34:56+08:00",
            "2026-03-07T12:34:56.123+08:00",
            "2024-03-10T06:30:00Z",
            "2024-03-10T07:30:00.250Z",
            "2024-11-03T05:30:00Z",
            "1970-01-01T00:00:00Z",
            "not-a-date",
        ]
        for s in isoInputs {
            let old = legacyParseISO(s)
            let new = MetadataReader.parseISO(s)
            XCTAssertEqual(new, old, "parseISO mismatch for \(s)")
            if let old, let new {
                XCTAssertEqual(ISO8601.string(from: new), ISO8601.string(from: old), "ISO string mismatch for \(s)")
                let oldOffset = offsetFromISO(s)
                let newOffset = MetadataReader.offset(fromISO: s)
                XCTAssertEqual(newOffset, oldOffset, "offset mismatch for \(s)")
                let oldZone = oldOffset.flatMap { legacyTimeZone($0) }
                let newZone = newOffset.flatMap { MetadataReader.timeZone($0) }
                XCTAssertEqual(MetadataReader.localDateString(new, in: newZone),
                               legacyLocalDateString(old, in: oldZone),
                               "local date mismatch for \(s)")
            }
        }

        let exifInputs: [(String, String?)] = [
            ("2026:03:07 12:34:56", "+08:00"),
            ("2026:03:07 12:34:56", "-05:00"),
            ("2026:03:07 12:34:56", "Z"),
            ("2026:03:07 12:34:56", nil),
            ("2026:03:07 12:34:56", "+99:99"),
            ("2024:03:10 02:30:00", nil),
            ("2024:11:03 01:30:00", "-05:00"),
            ("1970:01:01 00:00:00", "Z"),
            ("bad-exif-date", "+08:00"),
        ]
        for (s, offset) in exifInputs {
            let oldDate = legacyParseEXIF(s, offsetString: offset)
            let newDate = MetadataReader.parseEXIF(s, offsetString: offset)
            XCTAssertEqual(newDate, oldDate, "parseEXIF mismatch for \(s) offset \(offset ?? "nil")")
            if let oldDate, let newDate {
                let oldZone = offset.flatMap { legacyTimeZone($0) }
                let newOffsetZone = offset.flatMap { MetadataReader.timeZone($0) }
                XCTAssertEqual(newOffsetZone?.secondsFromGMT(), oldZone?.secondsFromGMT())
                XCTAssertEqual(MetadataReader.localDateString(newDate, in: newOffsetZone),
                               legacyLocalDateString(oldDate, in: oldZone),
                               "EXIF local date mismatch for \(s) offset \(offset ?? "nil")")
                XCTAssertEqual(ISO8601.string(from: newDate), ISO8601.string(from: oldDate))
            }
        }

        let dates: [Date] = [
            Date(timeIntervalSince1970: 0),
            Date(timeIntervalSince1970: 946684800),
            Date(timeIntervalSince1970: 1_410_000_000),
            Date(timeIntervalSince1970: 1_710_057_600),   // 2024-03-10T08:00:00Z (US DST spring)
            Date(timeIntervalSince1970: 1_730_611_800),   // 2024-11-03T05:30:00Z (US DST fall)
            Date(timeIntervalSince1970: 1_772_000_000),
        ]
        let zones: [TimeZone?] = [
            nil,
            TimeZone(secondsFromGMT: 0),
            TimeZone(secondsFromGMT: 8 * 3600),
            TimeZone(secondsFromGMT: -5 * 3600),
            TimeZone(identifier: "America/New_York"),
            TimeZone(identifier: "America/Los_Angeles"),
            TimeZone(identifier: "Asia/Shanghai"),
        ]
        for date in dates {
            for zone in zones {
                XCTAssertEqual(MetadataReader.localDateString(date, in: zone),
                               legacyLocalDateString(date, in: zone),
                               "localDateString mismatch at \(date) zone \(zone?.identifier ?? "current")")
            }
        }
    }

    private func offsetFromISO(_ s: String) -> String? {
        guard let range = s.range(of: #"[+-]\d{2}:\d{2}$|Z$"#, options: .regularExpression) else { return nil }
        return String(s[range])
    }

    private func expectedConcurrentSnapshot() -> [String] {
        let isoInputs = [
            "2026-03-07T12:34:56Z",
            "2026-03-07T12:34:56.789Z",
            "2026-03-07T12:34:56+08:00",
            "2026-03-07T12:34:56.123+08:00",
            "2024-03-10T06:30:00Z",
            "2024-11-03T05:30:00Z",
            "bad-iso",
        ]
        let exifInputs: [(String, String?)] = [
            ("2026:03:07 12:34:56", "+08:00"),
            ("2026:03:07 12:34:56", "-05:00"),
            ("2026:03:07 12:34:56", "Z"),
            ("2026:03:07 12:34:56", nil),
            ("2026:03:07 12:34:56", "+99:99"),
            ("2024:03:10 02:30:00", nil),
            ("2024:11:03 01:30:00", "-05:00"),
            ("bad-exif-date", "+08:00"),
        ]
        let dates = [
            Date(timeIntervalSince1970: 0),
            Date(timeIntervalSince1970: 1_710_057_600),
            Date(timeIntervalSince1970: 1_730_611_800),
            Date(timeIntervalSince1970: 1_772_000_000),
        ]
        let zones: [TimeZone?] = [
            nil,
            TimeZone(secondsFromGMT: 8 * 3600),
            TimeZone(secondsFromGMT: -5 * 3600),
            TimeZone(identifier: "America/New_York"),
            TimeZone(identifier: "America/Los_Angeles"),
        ]
        var out: [String] = []
        for s in isoInputs {
            if let d = legacyParseISO(s) {
                let zone = offsetFromISO(s).flatMap { legacyTimeZone($0) }
                out.append("iso|\(d.timeIntervalSince1970)|\(legacyLocalDateString(d, in: zone))")
            } else {
                out.append("iso|nil")
            }
        }
        for (s, off) in exifInputs {
            if let d = legacyParseEXIF(s, offsetString: off) {
                let zone = off.flatMap { legacyTimeZone($0) }
                out.append("exif|\(d.timeIntervalSince1970)|\(legacyLocalDateString(d, in: zone))")
            } else {
                out.append("exif|nil")
            }
        }
        for date in dates {
            for zone in zones {
                out.append("local|\(legacyLocalDateString(date, in: zone))")
            }
        }
        return out
    }

    private func actualConcurrentSnapshot() -> [String] {
        let isoInputs = [
            "2026-03-07T12:34:56Z",
            "2026-03-07T12:34:56.789Z",
            "2026-03-07T12:34:56+08:00",
            "2026-03-07T12:34:56.123+08:00",
            "2024-03-10T06:30:00Z",
            "2024-11-03T05:30:00Z",
            "bad-iso",
        ]
        let exifInputs: [(String, String?)] = [
            ("2026:03:07 12:34:56", "+08:00"),
            ("2026:03:07 12:34:56", "-05:00"),
            ("2026:03:07 12:34:56", "Z"),
            ("2026:03:07 12:34:56", nil),
            ("2026:03:07 12:34:56", "+99:99"),
            ("2024:03:10 02:30:00", nil),
            ("2024:11:03 01:30:00", "-05:00"),
            ("bad-exif-date", "+08:00"),
        ]
        let dates = [
            Date(timeIntervalSince1970: 0),
            Date(timeIntervalSince1970: 1_710_057_600),
            Date(timeIntervalSince1970: 1_730_611_800),
            Date(timeIntervalSince1970: 1_772_000_000),
        ]
        let zones: [TimeZone?] = [
            nil,
            TimeZone(secondsFromGMT: 8 * 3600),
            TimeZone(secondsFromGMT: -5 * 3600),
            TimeZone(identifier: "America/New_York"),
            TimeZone(identifier: "America/Los_Angeles"),
        ]
        var out: [String] = []
        for s in isoInputs {
            if let d = MetadataReader.parseISO(s) {
                let zone = MetadataReader.offset(fromISO: s).flatMap { MetadataReader.timeZone($0) }
                out.append("iso|\(d.timeIntervalSince1970)|\(MetadataReader.localDateString(d, in: zone))")
            } else {
                out.append("iso|nil")
            }
        }
        for (s, off) in exifInputs {
            if let d = MetadataReader.parseEXIF(s, offsetString: off) {
                let zone = off.flatMap { MetadataReader.timeZone($0) }
                out.append("exif|\(d.timeIntervalSince1970)|\(MetadataReader.localDateString(d, in: zone))")
            } else {
                out.append("exif|nil")
            }
        }
        for date in dates {
            for zone in zones {
                out.append("local|\(MetadataReader.localDateString(date, in: zone))")
            }
        }
        return out
    }

    func testConcurrentDateParsingIsConsistentAndOrdered() {
        let expected = expectedConcurrentSnapshot()
        let workers = 8
        let iterations = 30
        let lock = NSLock()

        func runPass() -> [[String]] {
            var results = Array(repeating: [String](), count: workers)
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                var last: [String] = []
                for _ in 0..<iterations {
                    last = actualConcurrentSnapshot()
                }
                lock.lock()
                results[worker] = last
                lock.unlock()
            }
            return results
        }

        let pass1 = runPass()
        let pass2 = runPass()
        for worker in 0..<workers {
            XCTAssertEqual(pass1[worker], expected, "worker \(worker) pass1 mismatch")
            XCTAssertEqual(pass2[worker], expected, "worker \(worker) pass2 mismatch")
            XCTAssertEqual(pass1[worker], pass2[worker], "worker \(worker) passes differ")
        }
        XCTAssertEqual(pass1, pass2)
        XCTAssertEqual(Set(pass1).count, 1)
    }

    // MARK: - keywordCounts equivalence

    private func makeTemporaryCatalog(_ label: String) throws -> (Catalog, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-opt764-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pkg = dir.appendingPathComponent("catalog.\(LibraryLayout.packageExtension)")
        let catalog = try Catalog.create(at: pkg)
        return (catalog, dir)
    }

    func testKeywordCountsMatchesLegacyDistinctQuery() throws {
        let (catalog, dir) = try makeTemporaryCatalog("keywords")
        defer { try? FileManager.default.removeItem(at: dir) }

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [dir.appendingPathComponent("src").path])
            for (id, deleted) in [("a1", 0), ("a2", 0), ("a3", 1), ("a4", 0), ("a5", 1)] {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 10, 0, ?, '2026-01-01T00:00:00Z', ?)
                    """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-\(id)", deleted])
            }
            for (id, name) in [("k1", "Travel"), ("k2", "食品"), ("k3", "Night"), ("k4", "Orphan")] {
                try db.execute(sql: "INSERT INTO keywords(id, name, parent_id) VALUES(?, ?, NULL)",
                               arguments: [id, name])
            }
            // Travel: a1, a2 active + a3 deleted; repeated association attempts must not duplicate.
            for aid in ["a1", "a1", "a2", "a3"] {
                try db.execute(sql: "INSERT OR IGNORE INTO photo_keywords(asset_id, keyword_id) VALUES(?, 'k1')",
                               arguments: [aid])
            }
            // 食品: a1, a4 active.
            for aid in ["a1", "a4", "a4"] {
                try db.execute(sql: "INSERT OR IGNORE INTO photo_keywords(asset_id, keyword_id) VALUES(?, 'k2')",
                               arguments: [aid])
            }
            // Night: a2 active + a3, a5 deleted (only 1 active).
            for aid in ["a2", "a3", "a5"] {
                try db.execute(sql: "INSERT OR IGNORE INTO photo_keywords(asset_id, keyword_id) VALUES(?, 'k3')",
                               arguments: [aid])
            }
            // Orphan k4 has no links and must be excluded.
        }

        let legacy: [[String]] = try catalog.dbQueue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT k.id AS id, k.name AS name, COUNT(DISTINCT a.id) AS n
                FROM keywords k
                JOIN photo_keywords pk ON pk.keyword_id = k.id
                JOIN assets a ON a.id = pk.asset_id AND a.deleted = 0
                GROUP BY k.id
                HAVING n > 0
                ORDER BY n DESC, k.name ASC
                """).map { row in
                    let id: String = row["id"]
                    let name: String = row["name"]
                    let n: Int = row["n"]
                    return [id, name, String(n)]
                }
        }
        let actual = try catalog.keywordCounts().map { [$0.id, $0.name, String($0.assetCount)] }
        XCTAssertEqual(actual, legacy)
        XCTAssertEqual(actual.count, 3)
        let byName = Dictionary(uniqueKeysWithValues: try catalog.keywordCounts().map { ($0.name, $0.assetCount) })
        XCTAssertEqual(byName, ["Travel": 2, "食品": 2, "Night": 1])
        XCTAssertFalse(actual.contains { $0[1] == "Orphan" })
    }

    // MARK: - Benchmarks (PHOTONS_BENCH=1 gate)

    func testDateFormatterCacheBenchmarkWhenEnabled() {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else { return }

        let utcFormatter = DateFormatter()
        utcFormatter.locale = Locale(identifier: "en_US_POSIX")
        utcFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        utcFormatter.dateFormat = "yyyy:MM:dd HH:mm:ss"

        let offsets: [String?] = ["+08:00", "-05:00", "Z", nil, "+99:99"]
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let inputs: [(String, String?)] = (0..<2000).map { i in
            let d = base.addingTimeInterval(Double(i) * 137.25)
            return (utcFormatter.string(from: d), offsets[i % offsets.count])
        }

        // Warm the cache so we measure steady-state reuse.
        for (s, off) in inputs {
            let d = MetadataReader.parseEXIF(s, offsetString: off)
            _ = MetadataReader.localDateString(d ?? base, in: off.flatMap { MetadataReader.timeZone($0) })
        }

        let epoch = Date(timeIntervalSince1970: 0)
        var oldSeconds = 0.0
        var newSeconds = 0.0
        var checksum = 0
        for (i, item) in inputs.enumerated() {
            let (s, off) = item
            if i % 2 == 0 {
                let t0 = CFAbsoluteTimeGetCurrent()
                let od = legacyParseEXIF(s, offsetString: off)
                let ol = legacyLocalDateString(od ?? epoch, in: off.flatMap { legacyTimeZone($0) })
                let t1 = CFAbsoluteTimeGetCurrent()
                let nd = MetadataReader.parseEXIF(s, offsetString: off)
                let nl = MetadataReader.localDateString(nd ?? epoch, in: off.flatMap { MetadataReader.timeZone($0) })
                let t2 = CFAbsoluteTimeGetCurrent()
                oldSeconds += t1 - t0
                newSeconds += t2 - t1
                checksum += (od == nd && ol == nl) ? 1 : 0
            } else {
                let t0 = CFAbsoluteTimeGetCurrent()
                let nd = MetadataReader.parseEXIF(s, offsetString: off)
                let nl = MetadataReader.localDateString(nd ?? epoch, in: off.flatMap { MetadataReader.timeZone($0) })
                let t1 = CFAbsoluteTimeGetCurrent()
                let od = legacyParseEXIF(s, offsetString: off)
                let ol = legacyLocalDateString(od ?? epoch, in: off.flatMap { legacyTimeZone($0) })
                let t2 = CFAbsoluteTimeGetCurrent()
                newSeconds += t1 - t0
                oldSeconds += t2 - t1
                checksum += (od == nd && ol == nl) ? 1 : 0
            }
        }
        XCTAssertEqual(checksum, inputs.count)
        let oldMs = oldSeconds * 1000
        let newMs = newSeconds * 1000
        print(String(format: "OPT764_BENCH exif+local date(2000) old=%.3fms new=%.3fms", oldMs, newMs))
        XCTAssertGreaterThan(oldMs, 0)
        XCTAssertGreaterThan(newMs, 0)
        XCTAssertLessThan(newMs, oldMs, "cached DateFormatter path must be faster than per-call creation")

        // ISO8601 path: same 2000 timestamps formatted as ISO strings.
        let isoInputs: [String] = (0..<2000).map { i in
            let d = base.addingTimeInterval(Double(i) * 137.25)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.string(from: d)
        }
        func legacyParseISO(_ s: String) -> Date? {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        }
        var oldIso = 0.0
        var newIso = 0.0
        var isoChecksum = 0
        for (i, s) in isoInputs.enumerated() {
            if i % 2 == 0 {
                let t0 = CFAbsoluteTimeGetCurrent()
                let od = legacyParseISO(s)
                let t1 = CFAbsoluteTimeGetCurrent()
                let nd = MetadataReader.parseISO(s)
                let t2 = CFAbsoluteTimeGetCurrent()
                oldIso += t1 - t0
                newIso += t2 - t1
                isoChecksum += (od == nd) ? 1 : 0
            } else {
                let t0 = CFAbsoluteTimeGetCurrent()
                let nd = MetadataReader.parseISO(s)
                let t1 = CFAbsoluteTimeGetCurrent()
                let od = legacyParseISO(s)
                let t2 = CFAbsoluteTimeGetCurrent()
                newIso += t1 - t0
                oldIso += t2 - t1
                isoChecksum += (od == nd) ? 1 : 0
            }
        }
        XCTAssertEqual(isoChecksum, isoInputs.count)
        let oldIsoMs = oldIso * 1000
        let newIsoMs = newIso * 1000
        print(String(format: "OPT764_BENCH iso(2000) old=%.3fms new=%.3fms", oldIsoMs, newIsoMs))
        XCTAssertLessThan(newIsoMs, oldIsoMs, "cached ISO8601DateFormatter path must be faster")
    }

    func testKeywordCountsBenchmarkWhenEnabled() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else { return }
        let (catalog, dir) = try makeTemporaryCatalog("kwbench")
        defer { try? FileManager.default.removeItem(at: dir) }

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [dir.appendingPathComponent("src").path])
            for k in 0..<3 {
                try db.execute(sql: "INSERT INTO keywords(id, name, parent_id) VALUES(?, ?, NULL)",
                               arguments: ["k\(k)", "kw\(k)"])
            }
            for i in 0..<10_000 {
                let aid = "a\(i)"
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, imported_at, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 10, 0, ?, '2026-01-01T00:00:00Z', ?)
                    """, arguments: [aid, "\(aid).jpg", "\(aid).jpg", "h\(i)", i % 10 == 0 ? 1 : 0])
                for k in 0..<3 where (i + k) % 2 == 0 {
                    try db.execute(sql: "INSERT INTO photo_keywords(asset_id, keyword_id) VALUES(?, ?)",
                                   arguments: [aid, "k\(k)"])
                }
            }
        }

        let legacySQL = """
            SELECT k.id AS id, k.name AS name, COUNT(DISTINCT a.id) AS n
            FROM keywords k
            JOIN photo_keywords pk ON pk.keyword_id = k.id
            JOIN assets a ON a.id = pk.asset_id AND a.deleted = 0
            GROUP BY k.id
            HAVING n > 0
            ORDER BY n DESC, k.name ASC
            """
        func legacyCount() throws -> Int {
            try catalog.dbQueue.read { db in
                try Row.fetchAll(db, sql: legacySQL).count
            }
        }
        // Warm both paths before timing.
        for _ in 0..<2 {
            _ = try legacyCount()
            _ = try catalog.keywordCounts()
        }
        let runs = 20
        var oldSeconds = 0.0
        var newSeconds = 0.0
        var oldRows = 0
        var newRows = 0
        for i in 0..<runs {
            if i % 2 == 0 {
                let t0 = CFAbsoluteTimeGetCurrent()
                oldRows = try legacyCount()
                let t1 = CFAbsoluteTimeGetCurrent()
                newRows = try catalog.keywordCounts().count
                let t2 = CFAbsoluteTimeGetCurrent()
                oldSeconds += t1 - t0
                newSeconds += t2 - t1
            } else {
                let t0 = CFAbsoluteTimeGetCurrent()
                newRows = try catalog.keywordCounts().count
                let t1 = CFAbsoluteTimeGetCurrent()
                oldRows = try legacyCount()
                let t2 = CFAbsoluteTimeGetCurrent()
                newSeconds += t1 - t0
                oldSeconds += t2 - t1
            }
        }
        XCTAssertEqual(newRows, oldRows)
        let oldMs = oldSeconds * 1000 / Double(runs)
        let newMs = newSeconds * 1000 / Double(runs)
        print(String(format: "OPT764_BENCH keywordCounts(10k assets, avg of %d) old=%.3fms new=%.3fms", runs, oldMs, newMs))
        XCTAssertGreaterThan(oldMs, 0)
        XCTAssertGreaterThan(newMs, 0)
    }
}
