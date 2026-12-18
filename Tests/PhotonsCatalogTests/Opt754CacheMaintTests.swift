import XCTest
import Foundation
import Darwin
import PhotonsCore
@testable import PhotonsCatalog

/// 754 — `ThumbnailCache.removeAll` 复用 recipe digest/neutral 指纹/HD shard 路径，
/// `trim` 用一次遍历同时产出 payload 清单与待清理 tmp；下面用测试内置的旧实现参考做逐项等价断言。
final class Opt754CacheMaintTests: XCTestCase {

    private let fm = FileManager.default
    private var base: URL!

    override func setUpWithError() throws {
        base = fm.temporaryDirectory
            .appendingPathComponent("photons-opt754-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let base { try? fm.removeItem(at: base) }
    }

    // MARK: - fixtures

    private func makeRoot(_ name: String) throws -> URL {
        let url = base.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func hash(_ c: Character) -> String { String(repeating: String(c), count: 64) }

    private func jpeg(_ size: Int = 64, seed: Int = 0) -> Data {
        var bytes = [UInt8](repeating: UInt8(truncatingIfNeeded: seed), count: max(4, size))
        bytes[0] = 0xFF
        bytes[1] = 0xD8
        bytes[bytes.count - 2] = 0xFF
        bytes[bytes.count - 1] = 0xD9
        return Data(bytes)
    }

    private func heic(_ size: Int = 96, seed: Int = 0) -> Data {
        var bytes = [UInt8](repeating: UInt8(truncatingIfNeeded: seed), count: max(16, size))
        bytes[0] = 0; bytes[1] = 0; bytes[2] = 0; bytes[3] = 24
        bytes.replaceSubrange(4...7, with: Array("ftyp".utf8))
        bytes.replaceSubrange(8...11, with: Array("heic".utf8))
        return Data(bytes)
    }

    private func document(exposure: Double) -> EditModel {
        var d = EditModel.neutral
        d.light.exposure = exposure
        return d
    }

    private func json(_ document: EditModel) throws -> String {
        let data = try JSONEncoder().encode(document)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    private func setOwner(_ owner: String, at url: URL) {
        let value = Array(owner.utf8)
        value.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            _ = setxattr(url.path, ThumbnailCache.hdOwnerAttribute, base, value.count, 0, 0)
        }
    }

    private func plant(path: String, root: URL, payload: Data, mtime: Date,
                       owner: String? = nil) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: url)
        try fm.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        if let owner { setOwner(owner, at: url) }
    }

    private func plant(key: ThumbKey, root: URL, payload: Data, mtime: Date,
                       owner: String? = nil) throws {
        let url = key.relativePath(in: root)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: url)
        try fm.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        if let owner { setOwner(owner, at: url) }
    }

    private func relativePath(_ url: URL, under root: URL) -> String {
        let candidates = [url.path, url.standardizedFileURL.path, url.resolvingSymlinksInPath().path]
        let roots = [root.path, root.standardizedFileURL.path, root.resolvingSymlinksInPath().path]
        for prefix in roots.map({ $0.hasSuffix("/") ? $0 : $0 + "/" }) {
            for p in candidates where p.hasPrefix(prefix) {
                return String(p.dropFirst(prefix.count))
            }
        }
        return url.lastPathComponent
    }

    private func relativeFiles(under root: URL) -> Set<String> {
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                     options: []) else { return [] }
        var out: Set<String> = []
        for case let u as URL in en {
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if !isDir { out.insert(relativePath(u, under: root)) }
        }
        return out
    }

    private func touchedPaths(of cache: ThumbnailCache) -> Set<String> {
        let mirror = Mirror(reflecting: cache)
        guard let value = mirror.children.first(where: { $0.label == "touched" })?.value
                as? Set<String> else {
            XCTFail("could not inspect ThumbnailCache.touched")
            return []
        }
        return value
    }

    // MARK: - old references (kept verbatim as the equivalence oracle)

    private func legacyRemoveAll(root: URL, contentHash: String, developJSONs: [String]) -> Int {
        var removed = 0
        let recipes = developJSONs.isEmpty ? ["{}"] : Array(Set(developJSONs))
        for tier in ThumbTier.allCases {
            var keys = [ThumbKey.preview(contentHash: contentHash, tier: tier)]
            for json in recipes {
                keys.append(.graph(contentHash: contentHash, tier: tier, developJSON: json))
            }
            for key in keys {
                let path = key.relativePath(in: root)
                guard fm.fileExists(atPath: path.path) else { continue }
                if (try? fm.removeItem(at: path)) != nil { removed += 1 }
            }
        }
        var documents: [EditModel] = [.neutral]
        for json in recipes where json != "{}" {
            if let data = json.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(EditModel.self, from: data) {
                documents.append(decoded)
            }
        }
        for document in documents {
            for key in [ThumbKey.hd(contentHash: contentHash, document: document),
                        ThumbKey.hdJPEG(contentHash: contentHash, document: document)] {
                let path = key.relativePath(in: root)
                guard fm.fileExists(atPath: path.path) else { continue }
                if (try? fm.removeItem(at: path)) != nil { removed += 1 }
            }
        }
        let hdShard = ThumbKey.hd(contentHash: contentHash, document: .neutral)
            .relativePath(in: root).deletingLastPathComponent()
        for name in (try? fm.contentsOfDirectory(atPath: hdShard.path)) ?? []
        where name.hasSuffix(".heic") || name.hasSuffix(".jpg") {
            let path = hdShard.appendingPathComponent(name).path
            guard ThumbnailCache.hdOwner(ofFileAt: path) == contentHash else { continue }
            if (try? fm.removeItem(atPath: path)) != nil { removed += 1 }
        }
        return removed
    }

    private func legacyRemoveAll(root: URL, contentHash: String, developJSONs: [String],
                                 touched: inout Set<String>) -> Int {
        let removed = legacyRemoveAll(root: root, contentHash: contentHash, developJSONs: developJSONs)
        touched = touched.filter { !$0.contains(contentHash) }
        return removed
    }

    private static func isLegacyPayload(_ ext: String) -> Bool {
        let e = ext.lowercased()
        return e == "jpg" || e == "heic"
    }

    private func legacyInventory(root: URL) -> [(url: URL, bytes: Int64, modified: Date)] {
        guard let en = fm.enumerator(at: root,
                                     includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [(url: URL, bytes: Int64, modified: Date)] = []
        for case let u as URL in en where Self.isLegacyPayload(u.pathExtension) {
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            out.append((url: u, bytes: Int64(v?.fileSize ?? 0),
                        modified: v?.contentModificationDate ?? .distantPast))
        }
        return out.sorted { $0.modified < $1.modified }
    }

    private func legacyCleanTempFiles(root: URL, now: Date, report: inout ThumbnailCache.TrimReport) {
        var stack: [URL] = [root]
        while let dir = stack.popLast() {
            let children = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys:
                            [.isDirectoryKey, .contentModificationDateKey])) ?? []
            for child in children {
                let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir { stack.append(child); continue }
                guard child.lastPathComponent.contains(".tmp-") else { continue }
                let mtime = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                if now.timeIntervalSince(mtime) > 3600, (try? fm.removeItem(at: child)) != nil {
                    report.tempFiles += 1
                }
            }
        }
    }

    private func legacyTrim(root: URL, policy: ThumbnailCache.TrimPolicy, now: Date,
                            knownKeys: [ThumbKey]) -> ThumbnailCache.TrimReport {
        var report = ThumbnailCache.TrimReport()
        var trimmedOwners: [String: Int] = [:]
        let items = legacyInventory(root: root)
        report.totalBefore = items.reduce(0) { $0 + $1.bytes }

        var keyOf: [String: ThumbKey] = [:]
        for key in knownKeys { keyOf[key.digest] = key }
        let present = Set(items.map { $0.url.deletingPathExtension().lastPathComponent })
        var graphPresent: Set<String> = []
        for key in knownKeys where key.pipeline == .graph && present.contains(key.digest) {
            graphPresent.insert("\(key.contentHash)|\(key.tier.rawValue)")
        }

        guard report.totalBefore > policy.budgetBytes
                || (policy.maxFiles > 0 && items.count > policy.maxFiles) else {
            report.totalAfter = report.totalBefore
            legacyCleanTempFiles(root: root, now: now, report: &report)
            return report
        }

        var remaining = report.totalBefore
        var removed: Set<String> = []
        var remainingCount = items.count

        func evict(_ item: (url: URL, bytes: Int64, modified: Date)) -> Int64 {
            guard remaining > policy.budgetBytes
                    || (policy.maxFiles > 0 && remainingCount > policy.maxFiles) else { return 0 }
            guard now.timeIntervalSince(item.modified) >= policy.protectWindow else { return 0 }
            guard !removed.contains(item.url.path) else { return 0 }
            let owner = ThumbnailCache.hdOwner(ofFileAt: item.url.path)
            guard (try? fm.removeItem(at: item.url)) != nil else { return 0 }
            if let owner { trimmedOwners[owner, default: 0] += 1 }
            removed.insert(item.url.path)
            remaining -= item.bytes
            remainingCount -= 1
            return item.bytes
        }

        func overBudget() -> Bool {
            remaining > policy.budgetBytes || (policy.maxFiles > 0 && remainingCount > policy.maxFiles)
        }

        for item in items {
            let digest = item.url.deletingPathExtension().lastPathComponent
            guard let key = keyOf[digest], key.pipeline == .preview else { continue }
            if graphPresent.contains("\(key.contentHash)|\(key.tier.rawValue)") {
                let freed = evict(item)
                if freed > 0 { report.shadowedPreviews += 1; report.evicted += 1; report.freedBytes += freed }
            }
        }

        for item in items where overBudget() {
            let digest = item.url.deletingPathExtension().lastPathComponent
            guard let key = keyOf[digest], key.tier.rank >= ThumbTier.t2048.rank else { continue }
            guard now.timeIntervalSince(item.modified) > policy.staleAfter else { continue }
            let freed = evict(item)
            if freed > 0 { report.staleLarge += 1; report.evicted += 1; report.freedBytes += freed }
        }

        for item in items where overBudget() {
            let freed = evict(item)
            if freed > 0 { report.lru += 1; report.evicted += 1; report.freedBytes += freed }
        }

        legacyCleanTempFiles(root: root, now: now, report: &report)
        report.totalAfter = remaining
        _ = trimmedOwners
        return report
    }

    private func assertReportsEqual(_ a: ThumbnailCache.TrimReport, _ b: ThumbnailCache.TrimReport,
                                    _ message: String, file: StaticString = #filePath,
                                    line: UInt = #line) {
        XCTAssertEqual(a.totalBefore, b.totalBefore, "\(message) totalBefore", file: file, line: line)
        XCTAssertEqual(a.totalAfter, b.totalAfter, "\(message) totalAfter", file: file, line: line)
        XCTAssertEqual(a.evicted, b.evicted, "\(message) evicted", file: file, line: line)
        XCTAssertEqual(a.freedBytes, b.freedBytes, "\(message) freedBytes", file: file, line: line)
        XCTAssertEqual(a.shadowedPreviews, b.shadowedPreviews, "\(message) shadowedPreviews", file: file, line: line)
        XCTAssertEqual(a.staleLarge, b.staleLarge, "\(message) staleLarge", file: file, line: line)
        XCTAssertEqual(a.lru, b.lru, "\(message) lru", file: file, line: line)
        XCTAssertEqual(a.tempFiles, b.tempFiles, "\(message) tempFiles", file: file, line: line)
    }

    // MARK: - removeAll equivalence

    func testRemoveAllMatchesLegacyReferenceAndAudit() throws {
        let newRoot = try makeRoot("remove-new")
        let oldRoot = try makeRoot("remove-old")
        let newCache = try ThumbnailCache(root: newRoot)
        _ = try ThumbnailCache(root: oldRoot)

        let content = "ab" + String(repeating: "1", count: 62)
        let other = "ab11" + String(repeating: "2", count: 60)
        XCTAssertEqual(ThumbKey.preview(contentHash: content, tier: .t256).contentShard0,
                       ThumbKey.preview(contentHash: other, tier: .t256).contentShard0)
        let docA = document(exposure: 0.5)
        let docB = document(exposure: 1.25)
        let docUnknown = document(exposure: 2.75)
        let jsonA = try json(docA)
        let jsonB = try json(docB)
        let invalidJSON = #"{"light": {"exposureEV": "#
        let developJSONs = ["{}", jsonA, jsonB, invalidJSON]
        let now = Date()

        func plantAll(_ root: URL) throws {
            var t = 0
            func nextDate() -> Date {
                t -= 1
                return now.addingTimeInterval(Double(t) * 60)
            }
            // Legacy previews across every tier.
            for tier in ThumbTier.allCases {
                try plant(key: .preview(contentHash: content, tier: tier), root: root,
                          payload: jpeg(80, seed: t), mtime: nextDate())
            }
            // Graph recipes: "{}" every tier, plus subset per document/invalid JSON.
            for tier in ThumbTier.allCases {
                try plant(key: .graph(contentHash: content, tier: tier, developJSON: "{}"), root: root,
                          payload: jpeg(81, seed: t), mtime: nextDate())
            }
            for tier in [ThumbTier.t256, .t512, .t1024] {
                try plant(key: .graph(contentHash: content, tier: tier, developJSON: jsonA), root: root,
                          payload: jpeg(82, seed: t), mtime: nextDate())
            }
            for tier in [ThumbTier.t512, .t2048] {
                try plant(key: .graph(contentHash: content, tier: tier, developJSON: jsonB), root: root,
                          payload: jpeg(83, seed: t), mtime: nextDate())
            }
            try plant(key: .graph(contentHash: content, tier: .t4096, developJSON: invalidJSON), root: root,
                      payload: jpeg(84, seed: t), mtime: nextDate())
            // Known HD documents: both families.
            for doc in [EditModel.neutral, docA, docB] {
                try plant(key: .hd(contentHash: content, document: doc), root: root,
                          payload: heic(96, seed: t), mtime: nextDate(), owner: content)
                try plant(key: .hdJPEG(contentHash: content, document: doc), root: root,
                          payload: jpeg(96, seed: t), mtime: nextDate(), owner: content)
            }
            // Unknown document's extra HD files, found through the content shard + owner tag.
            try plant(key: .hd(contentHash: content, document: docUnknown), root: root,
                      payload: heic(97, seed: t), mtime: nextDate(), owner: content)
            try plant(key: .hdJPEG(contentHash: content, document: docUnknown), root: root,
                      payload: jpeg(97, seed: t), mtime: nextDate(), owner: content)
            // Another photo sharing the shard, plus unowned/unrelated files: all survive.
            try plant(key: .hd(contentHash: other, document: docUnknown), root: root,
                      payload: heic(98, seed: t), mtime: nextDate(), owner: other)
            try plant(key: .hdJPEG(contentHash: other, document: .neutral), root: root,
                      payload: jpeg(98, seed: t), mtime: nextDate(), owner: other)
            try plant(key: .preview(contentHash: other, tier: .t256), root: root,
                      payload: jpeg(85, seed: t), mtime: nextDate())
            try plant(path: "hd/\(contentShard0(content))/\(contentShard1(content))/unowned.heic",
                      root: root, payload: heic(99, seed: t), mtime: nextDate())
            try plant(path: "hd/\(contentShard0(content))/\(contentShard1(content))/notes.txt",
                      root: root, payload: Data("keep".utf8), mtime: nextDate())
        }

        func contentShard0(_ h: String) -> String { String(h.prefix(2)) }
        func contentShard1(_ h: String) -> String { String(h.dropFirst(2).prefix(2)) }

        try plantAll(newRoot)
        try plantAll(oldRoot)

        let oldRemoved = legacyRemoveAll(root: oldRoot, contentHash: content, developJSONs: developJSONs)
        let newRemoved = newCache.removeAll(contentHash: content, developJSONs: developJSONs)

        XCTAssertEqual(oldRemoved, 24, "fixture reference count")
        XCTAssertEqual(newRemoved, oldRemoved, "removed count must match the old implementation")
        let newRemaining = relativeFiles(under: newRoot)
        let oldRemaining = relativeFiles(under: oldRoot)
        XCTAssertEqual(newRemaining, oldRemaining, "the exact remaining file set must match")
        XCTAssertTrue(newRemaining.contains { $0.hasSuffix("unowned.heic") }, "unowned HD file survives")
        XCTAssertTrue(newRemaining.contains { $0.hasSuffix("notes.txt") }, "non-payload survives")

        let audit = newCache.retentionAudit
        XCTAssertEqual(audit.removeAllCalls, 1)
        XCTAssertEqual(audit.deletedByRemoveAll, [content: oldRemoved])
        XCTAssertNil(audit.deletedByRemoveAll[other])
    }

    func testRemoveAllTouchedClearsOnlyOwnPathsAndResetStatsEmpties() throws {
        let root = try makeRoot("touched")
        let cache = try ThumbnailCache(root: root)
        let contentA = hash("a")
        let contentB = hash("b")
        let keyA = ThumbKey.preview(contentHash: contentA, tier: .t256)
        let keyB = ThumbKey.preview(contentHash: contentB, tier: .t256)
        try cache.store(jpeg(120, seed: 1), for: keyA)
        try cache.store(jpeg(120, seed: 2), for: keyB)
        XCTAssertNotNil(cache.data(for: keyA))
        XCTAssertNotNil(cache.data(for: keyB))
        XCTAssertEqual(touchedPaths(of: cache),
                       [cache.url(for: keyA).path, cache.url(for: keyB).path])

        XCTAssertEqual(cache.removeAll(contentHash: contentB), 1)
        XCTAssertEqual(touchedPaths(of: cache), [cache.url(for: keyA).path],
                       "removeAll drops only its own candidate paths from touched")

        for i in 0..<20 {
            let other = String(format: "%064x", i + 10_000)
            XCTAssertEqual(cache.removeAll(contentHash: other), 0)
        }
        XCTAssertEqual(touchedPaths(of: cache), [cache.url(for: keyA).path],
                       "deleting other assets must not grow or disturb touched")

        cache.resetStats()
        XCTAssertTrue(touchedPaths(of: cache).isEmpty, "resetStats clears touched")
    }

    // MARK: - trim equivalence

    private enum Location {
        case key(ThumbKey)
        case path(String)
    }

    private struct TrimFixture {
        let knownKeys: [ThumbKey]
        let payloads: [(Location, Int, TimeInterval)]
        let temps: [(String, Int, TimeInterval)]
    }

    private func trimFixture() throws -> TrimFixture {
        let a = hash("a")
        let b = hash("b")
        let c = hash("c")
        let shadowedPreview = ThumbKey.preview(contentHash: a, tier: .t256)
        let shadowGraph = ThumbKey.graph(contentHash: a, tier: .t256, developJSON: "{}")
        let normalPreview = ThumbKey.preview(contentHash: a, tier: .t512)
        let normalGraph = ThumbKey.graph(contentHash: a, tier: .t512, developJSON: "{}")
        let staleGraph = ThumbKey.graph(contentHash: b, tier: .t2048, developJSON: "{}")
        let staleHD = ThumbKey.hd(contentHash: b, document: .neutral)
        let hdJPEGNormal = ThumbKey.hdJPEG(contentHash: b, document: .neutral)
        let normalGraphC = ThumbKey.graph(contentHash: c, tier: .t1024, developJSON: "{}")

        let payloads: [(Location, Int, TimeInterval)] = [
            (.key(shadowedPreview), 1001, -100),
            (.key(shadowGraph), 1102, -110),
            (.key(normalPreview), 1203, -5 * 86_400 - 1),
            (.key(normalGraph), 1304, -4 * 86_400 - 2),
            (.key(staleGraph), 1405, -35 * 86_400 - 3),
            (.key(staleHD), 1506, -40 * 86_400 - 4),
            (.key(hdJPEGNormal), 1607, -3 * 86_400 - 5),
            (.key(normalGraphC), 1708, -2 * 86_400 - 6),
            (.path("p/zz/yy/unknown.jpg"), 1809, -10 * 86_400 - 7),
            (.path("p/de/ad/nested.jpg"), 1910, -8 * 86_400 - 8),
            (.path("weird.tmp-dir/normal.jpg"), 2300, -6 * 86_400 - 30),
            // Hidden file/directory payloads: excluded from inventory by .skipsHiddenFiles.
            (.path(".hidden/inside.jpg"), 2011, -1 * 86_400 - 9),
            (.path(".dotfile.jpg"), 2112, -50),
            // Old temp with payload extension, not hidden: both inventory and temp cleanup see it.
            (.path("p/aa/cc/nested2.tmp-old.jpg"), 2213, -7210),
        ]
        let temps: [(String, Int, TimeInterval)] = [
            (".deadbeef.tmp-old", 300, -7220),
            ("fresh.tmp-new", 301, -200),
            (".hidden/old.tmp-999", 302, -7242),
            (".hidden/fresh.tmp-1", 303, -300),
            (".hidden/deep/very-old.tmp-5", 306, -9000),
            ("sub/dir/very-old.tmp-777", 304, -8000),
            ("sub/dir/very-fresh.tmp-777", 305, -400),
        ]
        return TrimFixture(
            knownKeys: [shadowedPreview, shadowGraph, normalPreview, normalGraph,
                        staleGraph, staleHD, hdJPEGNormal, normalGraphC],
            payloads: payloads, temps: temps)
    }

    private func plant(_ fixture: TrimFixture, root: URL, now: Date) throws {
        for (i, entry) in fixture.payloads.enumerated() {
            let (location, size, offset) = entry
            let data = jpeg(size, seed: i)
            let mtime = now.addingTimeInterval(offset)
            switch location {
            case .key(let key):
                let owner = key.spec.isHDFamily ? key.contentHash : nil
                try plant(key: key, root: root, payload: data, mtime: mtime, owner: owner)
            case .path(let path):
                try plant(path: path, root: root, payload: data, mtime: mtime)
            }
        }
        for (i, entry) in fixture.temps.enumerated() {
            let (path, size, offset) = entry
            try plant(path: path, root: root, payload: Data(repeating: UInt8(i), count: size),
                      mtime: now.addingTimeInterval(offset))
        }
        try plant(path: "notes.txt", root: root, payload: Data("notes".utf8),
                  mtime: now.addingTimeInterval(-1234))
    }

    func testTrimMatchesLegacyAcrossBudgetModes() throws {
        let fixture = try trimFixture()
        let now = Date()

        for overBudget in [false, true] {
            let newRoot = try makeRoot(overBudget ? "trim-over-new" : "trim-within-new")
            let oldRoot = try makeRoot(overBudget ? "trim-over-old" : "trim-within-old")
            let previewCache = try ThumbnailCache(root: newRoot)
            _ = try ThumbnailCache(root: oldRoot)
            try plant(fixture, root: newRoot, now: now)
            try plant(fixture, root: oldRoot, now: now)

            let itemsTotal = previewCache.inventory().reduce(Int64(0)) { $0 + $1.bytes }
            let policy: ThumbnailCache.TrimPolicy = overBudget
                ? .init(budgetBytes: max(1, itemsTotal / 2), protectWindow: 0,
                        staleAfter: 30 * 86_400, maxFiles: 50_000)
                : .init(budgetBytes: itemsTotal * 4, protectWindow: 600,
                        staleAfter: 30 * 86_400, maxFiles: 50_000)
            previewCache.policy = policy

            let newReport = previewCache.trim(now: now, knownKeys: fixture.knownKeys)
            let oldReport = legacyTrim(root: oldRoot, policy: policy, now: now,
                                       knownKeys: fixture.knownKeys)
            assertReportsEqual(newReport, oldReport, overBudget ? "over-budget" : "within-budget")

            if overBudget {
                XCTAssertGreaterThan(newReport.evicted, 0)
                XCTAssertEqual(newReport.shadowedPreviews, 2, "rule ① must fire for both known preview/graph pairs")
                XCTAssertGreaterThan(newReport.staleLarge, 0, "rule ② must fire")
                XCTAssertGreaterThan(newReport.lru, 0, "rule ③ must finish to budget")
            } else {
                XCTAssertEqual(newReport.evicted, 0, "within budget: no payload eviction")
                XCTAssertEqual(newReport.tempFiles, 5, "stale temp files incl. hidden dirs and tmp payload")
            }

            let newRemaining = relativeFiles(under: newRoot)
            let oldRemaining = relativeFiles(under: oldRoot)
            XCTAssertEqual(newRemaining, oldRemaining,
                           "remaining relative path set must match (\(overBudget ? "over" : "within"))")
            XCTAssertTrue(newRemaining.contains(".hidden/inside.jpg"),
                          "hidden-dir payload is not an inventory item and must survive")
            XCTAssertTrue(newRemaining.contains(".dotfile.jpg"),
                          "hidden file payload is not an inventory item and must survive")
            XCTAssertFalse(newRemaining.contains(".hidden/old.tmp-999"),
                           "stale tmp under hidden dir must be removed")
            if !overBudget {
                XCTAssertTrue(newRemaining.contains("fresh.tmp-new"))
                XCTAssertTrue(newRemaining.contains(".hidden/fresh.tmp-1"))
                XCTAssertFalse(newRemaining.contains("p/aa/cc/nested2.tmp-old.jpg"))
            }
        }
    }

    // MARK: - benchmark gate

    private func elapsedMilliseconds(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func copyTree(_ template: URL, to name: String) throws -> URL {
        let dest = base.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try fm.copyItem(at: template, to: dest)
        return dest
    }

    private func makeBenchTrimTemplate(now: Date) throws -> (root: URL, tempPaths: [String]) {
        let root = try makeRoot("bench-trim-template")
        _ = try ThumbnailCache(root: root)
        var tempPaths: [String] = []
        var seq = 0
        for dirIndex in 0..<40 {
            let dir = String(format: "p/%02x/%02x", dirIndex, dirIndex &+ 1)
            try fm.createDirectory(at: root.appendingPathComponent(dir),
                                   withIntermediateDirectories: true)
            for fileIndex in 0..<50 {
                let name = String(format: "file%04d.jpg", dirIndex * 50 + fileIndex)
                let path = "\(dir)/\(name)"
                try plant(path: path, root: root, payload: jpeg(64, seed: seq),
                          mtime: now.addingTimeInterval(-Double(seq) * 10))
                seq += 1
            }
        }
        for i in 0..<100 {
            // Keep temp files inside `p/…` so a fresh `ThumbnailCache(root:)` init does not
            // treat a hidden root-level file as a superseded namespace child.
            let dirIndex = (i % 40)
            let dir = String(format: "p/%02x/%02x", dirIndex, dirIndex &+ 1)
            let name = String(format: ".dead%03d.tmp-old", i)
            let rel = "\(dir)/\(name)"
            try plant(path: rel, root: root, payload: Data(repeating: UInt8(i), count: 32),
                      mtime: now.addingTimeInterval(-9000 - Double(i)))
            tempPaths.append(rel)
        }
        return (root, tempPaths)
    }

    private func refreshTempMtimes(root: URL, tempPaths: [String], now: Date) throws {
        for (i, rel) in tempPaths.enumerated() {
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-9000 - Double(i))],
                                 ofItemAtPath: root.appendingPathComponent(rel).path)
        }
    }

    private func makeBenchRemoveTemplate(now: Date) throws -> (root: URL,
        assets: [(content: String, develops: [String])], unknownHD: [(path: String, owner: String)]) {
        let root = try makeRoot("bench-remove-template")
        _ = try ThumbnailCache(root: root)
        var assets: [(content: String, develops: [String])] = []
        var unknownHD: [(path: String, owner: String)] = []
        for i in 0..<50 {
            let content = String(format: "%064x", 0x3000 + i)
            let docJSON = try json(document(exposure: Double(i) + 0.75))
            let develops = ["{}", docJSON]
            assets.append((content, develops))
            let mtime = now.addingTimeInterval(-Double(i + 1) * 100)
            for tier in ThumbTier.allCases {
                try plant(key: .preview(contentHash: content, tier: tier), root: root,
                          payload: jpeg(64, seed: i), mtime: mtime)
                try plant(key: .graph(contentHash: content, tier: tier, developJSON: "{}"),
                          root: root, payload: jpeg(65, seed: i), mtime: mtime)
                try plant(key: .graph(contentHash: content, tier: tier, developJSON: docJSON),
                          root: root, payload: jpeg(66, seed: i), mtime: mtime)
            }
            for doc in [EditModel.neutral, document(exposure: Double(i) + 0.75)] {
                try plant(key: .hd(contentHash: content, document: doc), root: root,
                          payload: heic(96, seed: i), mtime: mtime, owner: content)
                try plant(key: .hdJPEG(contentHash: content, document: doc), root: root,
                          payload: jpeg(96, seed: i), mtime: mtime, owner: content)
            }
            let unknownKey = ThumbKey.hd(contentHash: content, document: document(exposure: 99))
            let rel = relativePath(unknownKey.relativePath(in: root), under: root)
            try plant(key: unknownKey, root: root, payload: heic(97, seed: i),
                      mtime: mtime, owner: content)
            unknownHD.append((rel, content))
        }
        return (root, assets, unknownHD)
    }

    func testOpt754Benchmark() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] != nil else {
            throw XCTSkip("set PHOTONS_BENCH=1 to run the opt754 benchmark")
        }
        let now = Date()
        let rounds = 3

        // trim: 2000 payload files + 100 stale .tmp files, within-budget path.
        let trimTemplate = try makeBenchTrimTemplate(now: now)
        let trimPolicy = ThumbnailCache.TrimPolicy(budgetBytes: 1_000_000_000,
                                                   protectWindow: 0,
                                                   staleAfter: 30 * 86_400)
        var oldTrimSamples: [Double] = []
        var newTrimSamples: [Double] = []
        for round in 0..<rounds {
            let oldRoot = try copyTree(trimTemplate.root, to: "bench-trim-old-\(round)")
            let newRoot = try copyTree(trimTemplate.root, to: "bench-trim-new-\(round)")
            try refreshTempMtimes(root: oldRoot, tempPaths: trimTemplate.tempPaths, now: now)
            try refreshTempMtimes(root: newRoot, tempPaths: trimTemplate.tempPaths, now: now)
            let newCache = try ThumbnailCache(root: newRoot, policy: trimPolicy)
            var oldReport = ThumbnailCache.TrimReport()
            var newReport = ThumbnailCache.TrimReport()
            if round.isMultiple(of: 2) {
                let oldMS = elapsedMilliseconds {
                    oldReport = self.legacyTrim(root: oldRoot, policy: trimPolicy,
                                                now: now, knownKeys: [])
                }
                let newMS = elapsedMilliseconds {
                    newReport = newCache.trim(now: now)
                }
                oldTrimSamples.append(oldMS)
                newTrimSamples.append(newMS)
            } else {
                let newMS = elapsedMilliseconds {
                    newReport = newCache.trim(now: now)
                }
                let oldMS = elapsedMilliseconds {
                    oldReport = self.legacyTrim(root: oldRoot, policy: trimPolicy,
                                                now: now, knownKeys: [])
                }
                oldTrimSamples.append(oldMS)
                newTrimSamples.append(newMS)
            }
            XCTAssertEqual(oldReport.tempFiles, 100)
            XCTAssertEqual(newReport.tempFiles, oldReport.tempFiles)
        }
        let oldTrimMedian = oldTrimSamples.sorted()[rounds / 2]
        let newTrimMedian = newTrimSamples.sorted()[rounds / 2]
        print(String(format: "Opt754BENCH trim old=%.2f ms new=%.2f ms (median of %d rounds; 2000 payload + 100 tmp)",
                     oldTrimMedian, newTrimMedian, rounds))

        // removeAll: 50 assets x 20 candidate/owned files, with touched populated by reads.
        let removeTemplate = try makeBenchRemoveTemplate(now: now)
        var oldRemoveSamples: [Double] = []
        var newRemoveSamples: [Double] = []
        for round in 0..<rounds {
            let oldRoot = try copyTree(removeTemplate.root, to: "bench-remove-old-\(round)")
            let newRoot = try copyTree(removeTemplate.root, to: "bench-remove-new-\(round)")
            for entry in removeTemplate.unknownHD {
                setOwner(entry.owner, at: oldRoot.appendingPathComponent(entry.path))
                setOwner(entry.owner, at: newRoot.appendingPathComponent(entry.path))
            }
            let newCache = try ThumbnailCache(root: newRoot)
            var oldTouched: Set<String> = []
            for asset in removeTemplate.assets {
                let preview = ThumbKey.preview(contentHash: asset.content, tier: .t256)
                XCTAssertNotNil(newCache.data(for: preview))
                oldTouched.insert(preview.relativePath(in: oldRoot).path)
            }
            var oldRemoved = 0
            var newRemoved = 0
            if round.isMultiple(of: 2) {
                let oldMS = elapsedMilliseconds {
                    for asset in removeTemplate.assets {
                        oldRemoved += self.legacyRemoveAll(root: oldRoot, contentHash: asset.content,
                                                           developJSONs: asset.develops,
                                                           touched: &oldTouched)
                    }
                }
                let newMS = elapsedMilliseconds {
                    for asset in removeTemplate.assets {
                        newRemoved += newCache.removeAll(contentHash: asset.content,
                                                         developJSONs: asset.develops)
                    }
                }
                oldRemoveSamples.append(oldMS)
                newRemoveSamples.append(newMS)
            } else {
                let newMS = elapsedMilliseconds {
                    for asset in removeTemplate.assets {
                        newRemoved += newCache.removeAll(contentHash: asset.content,
                                                         developJSONs: asset.develops)
                    }
                }
                let oldMS = elapsedMilliseconds {
                    for asset in removeTemplate.assets {
                        oldRemoved += self.legacyRemoveAll(root: oldRoot, contentHash: asset.content,
                                                           developJSONs: asset.develops,
                                                           touched: &oldTouched)
                    }
                }
                oldRemoveSamples.append(oldMS)
                newRemoveSamples.append(newMS)
            }
            XCTAssertEqual(oldRemoved, 50 * 20)
            XCTAssertEqual(newRemoved, oldRemoved)
        }
        let oldRemoveMedian = oldRemoveSamples.sorted()[rounds / 2]
        let newRemoveMedian = newRemoveSamples.sorted()[rounds / 2]
        print(String(format: "Opt754BENCH removeAll old=%.2f ms new=%.2f ms (median of %d rounds; 50 assets)",
                     oldRemoveMedian, newRemoveMedian, rounds))

        XCTAssertLessThan(newTrimMedian, oldTrimMedian)
        XCTAssertLessThan(newRemoveMedian, oldRemoveMedian)
    }
}
