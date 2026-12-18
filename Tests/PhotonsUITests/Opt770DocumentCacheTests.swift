import XCTest
import AppKit
import Dispatch
import GRDB
import PhotonsCatalog
import PhotonsCore
@testable import PhotonsUI

/// 770 — `ThumbnailProvider.document(from:)` decodes by `developJson` string, bounces repeats off a
/// bounded process-level cache, and the grid's `requestThumbnail` reuses the document/key that
/// `applyThumbnail` already computed for the same cell/tick.
final class Opt770DocumentCacheTests: XCTestCase {

    private func makeAsset(id: String = UUID().uuidString, developJson: String) -> Asset {
        Asset(id: id,
              sourceRootId: "root",
              relPath: "\(id).dng",
              filename: "\(id).dng",
              ext: "dng",
              kind: .raw,
              size: 1024,
              mtime: 0,
              contentHash: "hash-\(id)",
              developJson: developJson)
    }

    private func encode(exposure: Double) throws -> String {
        var doc = EditModel.neutral
        doc.light.exposure = exposure
        return try Catalog.encode(doc)
    }

    // MARK: - cache keyed by exact JSON string

    func testRepeatedDocumentCallsDecodeOnceAndReturnEqualValue() throws {
        ThumbnailProvider.resetDocumentCacheForTesting()
        let firstJSON = try encode(exposure: 1.25)
        let secondJSON = try encode(exposure: -0.75)
        let first = makeAsset(developJson: firstJSON)
        let second = makeAsset(developJson: secondJSON)

        let d0 = ThumbnailProvider.document(from: first)
        let d1 = ThumbnailProvider.document(from: first)
        let d2 = ThumbnailProvider.document(from: first)
        XCTAssertEqual(d0, d1)
        XCTAssertEqual(d1, d2)
        XCTAssertEqual(d0.light.exposure, 1.25, accuracy: 1e-9)
        XCTAssertEqual(ThumbnailProvider.documentDecodeCountForTesting, 1,
                       "same developJson: one decode, then cache hits")

        let other = ThumbnailProvider.document(from: second)
        XCTAssertEqual(other.light.exposure, -0.75, accuracy: 1e-9)
        XCTAssertEqual(ThumbnailProvider.documentDecodeCountForTesting, 2)

        let back = ThumbnailProvider.document(from: first)
        XCTAssertEqual(back.light.exposure, 1.25, accuracy: 1e-9)
        XCTAssertEqual(ThumbnailProvider.documentDecodeCountForTesting, 2,
                       "switching back is a hit, not another decode")
    }

    func testBadJSONReturnsNeutralAndIsCached() throws {
        ThumbnailProvider.resetDocumentCacheForTesting()
        let bad = makeAsset(developJson: "{ definitely not valid JSON")

        let first = ThumbnailProvider.document(from: bad)
        XCTAssertEqual(first, .neutral)
        XCTAssertEqual(ThumbnailProvider.documentDecodeCountForTesting, 1)

        let second = ThumbnailProvider.document(from: bad)
        XCTAssertEqual(second, .neutral)
        XCTAssertEqual(ThumbnailProvider.documentDecodeCountForTesting, 1,
                       "the neutral result for the bad blob is cached too")

        let empty = makeAsset(developJson: "")
        XCTAssertEqual(ThumbnailProvider.document(from: empty), .neutral,
                       "empty blob still behaves like the old guard")
    }

    func testSameAssetIDWithDifferentDevelopJSONDoesNotCrossContaminate() throws {
        ThumbnailProvider.resetDocumentCacheForTesting()
        let sharedID = "shared-asset-id-\(UUID().uuidString)"
        let a = makeAsset(id: sharedID, developJson: try encode(exposure: 0.4))
        let b = makeAsset(id: sharedID, developJson: try encode(exposure: -1.1))

        let first = ThumbnailProvider.document(from: a)
        let second = ThumbnailProvider.document(from: b)
        XCTAssertEqual(first.light.exposure, 0.4, accuracy: 1e-9)
        XCTAssertEqual(second.light.exposure, -1.1, accuracy: 1e-9,
                       "cache key is the developJson string, never the asset id")
        XCTAssertEqual(ThumbnailProvider.documentDecodeCountForTesting, 2)

        let firstAgain = ThumbnailProvider.document(from: a)
        XCTAssertEqual(firstAgain.light.exposure, 0.4, accuracy: 1e-9)
        XCTAssertEqual(ThumbnailProvider.documentDecodeCountForTesting, 2)
    }

    // MARK: - concurrency

    private final class MismatchBox: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var count = 0
        func increment() {
            lock.lock(); count += 1; lock.unlock()
        }
    }

    func testConcurrentCallsMatchDirectDecode() throws {
        let blobs = try (0 ..< 24).map { try encode(exposure: Double($0) * 0.125 - 1.0) }
        let expected: [EditModel] = try blobs.map { blob in
            try JSONDecoder().decode(EditModel.self, from: Data(blob.utf8))
        }
        let assets = blobs.enumerated().map { index, blob in
            makeAsset(id: "concurrent-\(index)", developJson: blob)
        }
        let mismatches = MismatchBox()
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)

        for _ in 0 ..< 8 {
            group.enter()
            queue.async {
                for _ in 0 ..< 8 {
                    for index in assets.indices {
                        let got = ThumbnailProvider.document(from: assets[index])
                        if got != expected[index] { mismatches.increment() }
                    }
                }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
        XCTAssertEqual(mismatches.count, 0, "every thread gets the same field-for-field document")
    }

    // MARK: - grid cell path

    /// A grid cell's `applyThumbnail` decodes the document and builds the HD key; the following
    /// `requestThumbnail` in the same tick must reuse both instead of decoding a second time.
    @MainActor
    func testGridApplyDecodesCellDocumentOnlyOnce() throws {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-opt770-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let packageURL = workDir.appendingPathComponent("Opt770.\(LibraryLayout.packageExtension)")
        let srcDir = workDir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let setup = try Catalog.create(at: packageURL)
        let root = try setup.ensureRoot(for: srcDir, mode: .reference)

        for i in 0 ..< 2 {
            let name = String(format: "IMG_%04d.dng", i)
            try Data("not-a-real-dng".utf8).write(to: srcDir.appendingPathComponent(name))
            let asset = Asset(sourceRootId: root.id,
                              relPath: name,
                              filename: name,
                              ext: "dng",
                              kind: .raw,
                              size: 1024,
                              mtime: 0,
                              contentHash: "grid-hash-\(i)-\(UUID().uuidString)",
                              width: 6000,
                              height: 4000,
                              captureTime: String(format: "2026-10-20T05:09:%02dZ", i),
                              cameraModel: "LEICA SL3",
                              cameraKey: "leica|sl3",
                              developJson: try encode(exposure: Double(i) * 0.5))
            try setup.dbQueue.write { db in try asset.insert(db) }
        }

        let session = CatalogSession()
        try session.open(packageURL)
        let grid = AssetGridController(session: session)
        _ = grid.view
        let window = TestWindows.make(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 1400, height: 900))
        grid.view.frame = NSRect(x: 0, y: 0, width: 1400, height: 780)
        window.contentView?.addSubview(grid.view)
        defer { window.orderOut(nil) }

        // Pick a row whose document comes from `developJson` (not the live anchor/session.edit).
        let index = session.assets.firstIndex(where: { $0.id != session.loadedEditAssetID }) ?? 0
        XCTAssertLessThan(index, session.assets.count)

        ThumbnailProvider.resetDocumentCacheForTesting()
        let before = ThumbnailProvider.documentDecodeCountForTesting
        _ = grid.collectionView(grid.collectionView,
                                itemForRepresentedObjectAt: IndexPath(item: index, section: 0))
        let delta = ThumbnailProvider.documentDecodeCountForTesting - before
        XCTAssertEqual(delta, 1,
                       "applyThumbnail + requestThumbnail for one cell must decode the document once, not twice")
    }

    // MARK: - benchmark (PHOTONS_BENCH=1 gate)

    func testDocumentCacheBenchmarkOldVsNew() throws {
        var assets: [Asset] = []
        var blobs: [String] = []
        for i in 0 ..< 200 {
            let blob = try encode(exposure: Double(i) / 100.0)
            blobs.append(blob)
            assets.append(makeAsset(id: "bench-\(i)", developJson: blob))
        }

        // Cold single decode.
        let coldStart = CACurrentMediaTime()
        let coldModel = try JSONDecoder().decode(EditModel.self, from: Data(blobs[0].utf8))
        XCTAssertEqual(coldModel.light.exposure, 0, accuracy: 1e-9)
        let coldSingleMs = (CACurrentMediaTime() - coldStart) * 1000

        // Cold fill of the new cache, then measure hits.
        ThumbnailProvider.resetDocumentCacheForTesting()
        let fillStart = CACurrentMediaTime()
        for asset in assets { _ = ThumbnailProvider.document(from: asset) }
        let coldFillMs = (CACurrentMediaTime() - fillStart) * 1000

        let oldPath: () -> Void = {
            for blob in blobs {
                _ = try? JSONDecoder().decode(EditModel.self, from: Data(blob.utf8))
            }
        }
        let newPath: () -> Void = {
            for asset in assets {
                _ = ThumbnailProvider.document(from: asset)
            }
        }

        var oldTotal = 0.0
        var newTotal = 0.0
        let passes = 6
        for pass in 0 ..< passes {
            if pass % 2 == 0 {
                let t = CACurrentMediaTime(); oldPath(); oldTotal += CACurrentMediaTime() - t
                let t2 = CACurrentMediaTime(); newPath(); newTotal += CACurrentMediaTime() - t2
            } else {
                let t2 = CACurrentMediaTime(); newPath(); newTotal += CACurrentMediaTime() - t2
                let t = CACurrentMediaTime(); oldPath(); oldTotal += CACurrentMediaTime() - t
            }
        }
        let oldMs = oldTotal * 1000
        let newMs = newTotal * 1000
        print(String(format: "770 bench: old %.2f ms · new %.2f ms · cold single %.2f ms · cold fill(200) %.2f ms · 200 docs × %d alternating passes",
                     oldMs, newMs, coldSingleMs, coldFillMs, passes))
        XCTAssertLessThan(newMs, oldMs, "cached lookups must beat repeated JSON decoding")
    }
}
