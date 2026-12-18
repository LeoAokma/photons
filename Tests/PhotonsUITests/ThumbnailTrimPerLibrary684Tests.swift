import XCTest
import Foundation
import PhotonsCatalog
@testable import PhotonsUI

/// 684 — trim 按 cache root 记账：切库后新库的缩略图缓存也要在后台 trim 一次；
/// 同一 session 重开同一个库仍只调度一次。
@MainActor
final class ThumbnailTrimPerLibrary684Tests: XCTestCase {

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("photons-684-\(UUID().uuidString)", isDirectory: true)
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

    func testSwitchingLibraryTrimsNewCacheToo() throws {
        let libraryA = try makeLibrary("A")
        let libraryB = try makeLibrary("B")
        let session = CatalogSession(remembersRecentLibrary: false)

        try session.open(libraryA)
        let cacheA = try XCTUnwrap(session.thumbnailCache)
        waitUntil { cacheA.retentionAudit.trimCalls == 1 }
        XCTAssertEqual(cacheA.retentionAudit.trimCalls, 1, "打开 A 后应后台 trim 一次")

        try session.open(libraryB)
        let cacheB = try XCTUnwrap(session.thumbnailCache)
        waitUntil { cacheB.retentionAudit.trimCalls == 1 }
        XCTAssertEqual(cacheB.retentionAudit.trimCalls, 1, "切到 B 后 B 的缓存也应后台 trim 一次")

        // 重开 A：open 每次会新建 ThumbnailCache 实例；上一次记账的 root 是 B，
        // 所以切回 A 会再调度一次（按最后一个 trimmedCacheRoot 记账）。
        try session.open(libraryA)
        let cacheA2 = try XCTUnwrap(session.thumbnailCache)
        waitUntil { cacheA2.retentionAudit.trimCalls == 1 }
        XCTAssertEqual(cacheA2.retentionAudit.trimCalls, 1, "切回 A 后 A 的新 cache 实例也应 trim 一次")

        // 紧接着再重开同一个 A：该 root 已记过账，不再调度。
        try session.open(libraryA)
        let cacheA3 = try XCTUnwrap(session.thumbnailCache)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(cacheA3.retentionAudit.trimCalls, 0, "同一 cache root 连续重开不应再次调度 trim")
    }

    func testSameLibraryReopenDoesNotScheduleAgain() throws {
        let libraryA = try makeLibrary("SameA")
        let session = CatalogSession(remembersRecentLibrary: false)

        try session.open(libraryA)
        let firstCache = try XCTUnwrap(session.thumbnailCache)
        waitUntil { firstCache.retentionAudit.trimCalls == 1 }
        XCTAssertEqual(firstCache.retentionAudit.trimCalls, 1, "首次打开应后台 trim 一次")

        try session.open(libraryA)
        let secondCache = try XCTUnwrap(session.thumbnailCache)
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(secondCache.retentionAudit.trimCalls, 0, "同一库重开不应再次调度 trim")
    }
}
