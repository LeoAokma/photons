import XCTest
import Foundation
import PhotonsCatalog
@testable import PhotonsUI

/// 649 — 开库后后台维护缩略图缓存：`CatalogSession.open` 异步跑一次全局 LRU `trim()`（含清临时文件）。
@MainActor
final class ThumbnailMaintenance649Tests: XCTestCase {

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("photons-649-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmp { try? FileManager.default.removeItem(at: tmp) }
    }

    private func makeLibrary(_ name: String) throws -> URL {
        let url = tmp.appendingPathComponent("\(name).photonslibrary", isDirectory: true)
        _ = try Catalog.create(at: url)
        return url
    }

    private func waitUntil(_ timeout: TimeInterval = 3, _ predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    func testOpenSchedulesBackgroundTrim() throws {
        let url = try makeLibrary("Trim649")
        let session = CatalogSession(remembersRecentLibrary: false)
        try session.open(url)
        let cache = try XCTUnwrap(session.thumbnailCache)
        let totalBefore = cache.totalBytes()

        waitUntil { cache.retentionAudit.trimCalls >= 1 }
        XCTAssertEqual(cache.retentionAudit.trimCalls, 1, "open 后在后台跑一次全局 trim")

        // 同一 session 重新打开同一个库不应再安排一次 trim。
        try session.open(url)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(cache.retentionAudit.trimCalls, 1, "每个 session 只 trim 一次")

        let totalAfter = cache.totalBytes()
        print("trimCalls=\(cache.retentionAudit.trimCalls) totalBefore=\(totalBefore) totalAfter=\(totalAfter)")
    }

    func testTrimStillRunsWhenCacheHasStaleTempFiles() throws {
        let url = try makeLibrary("Temp649")
        let layout = LibraryLayout(packageURL: url)
        let root = layout.cacheDirectory.appendingPathComponent("thumbs", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stale = root.appendingPathComponent(".deadbeef.tmp-649-12345678")
        try Data("stale".utf8).write(to: stale)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-3600)],
            ofItemAtPath: stale.path)

        let session = CatalogSession(remembersRecentLibrary: false)
        try session.open(url)
        let cache = try XCTUnwrap(session.thumbnailCache)

        let deadline = Date().addingTimeInterval(3)
        while (FileManager.default.fileExists(atPath: stale.path) || cache.retentionAudit.trimCalls == 0)
            && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertGreaterThanOrEqual(cache.retentionAudit.trimCalls, 1, "后台 trim 已运行")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "超过 1 小时的 .tmp 应被清掉")
    }
}
