import XCTest
import GRDB
import PhotonsCore
import PhotonsCatalog
@testable import PhotonsCatalog
@testable import PhotonsUI

/// 635 — the mask menu asks per file whether system semantic mattes exist, and Vision kinds stay
/// available regardless of the system-matte probe.
@MainActor
final class SemanticAvailability635Tests: XCTestCase {

    private var workDir: URL!
    private var packageURL: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-semav635-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        packageURL = workDir.appendingPathComponent("SemAv.\(LibraryLayout.packageExtension)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    // MARK: - fixtures

    @discardableResult
    private func insertAsset(_ catalog: Catalog, name: String) throws -> String {
        let rootDir = workDir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let root = try catalog.ensureRoot(for: rootDir, mode: .reference)
        let blob = try Catalog.encode(EditModel.neutral)
        let asset = Asset(sourceRootId: root.id,
                          relPath: name,
                          filename: name,
                          ext: "dng",
                          kind: .raw,
                          size: 1024, mtime: 0,
                          contentHash: UUID().uuidString,
                          width: nil,
                          height: nil,
                          developJson: blob)
        try catalog.dbQueue.write { db in
            try asset.insert(db)
            try AssetHistory(assetId: asset.id, seq: 1, developJson: blob,
                             label: "import", createdAt: ISO8601.now()).insert(db)
        }
        return asset.id
    }


    private func waitUntil(_ seconds: TimeInterval = 3, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !condition() && Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// Thread-safe call counter for the probe closure, which runs off the main actor.
    private final class ProbeCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = 0

        func increment() -> Int {
            lock.lock(); defer { lock.unlock() }
            storage += 1
            return storage
        }

        var value: Int {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
    }

    // MARK: - tests

    func testSystemMatteKindsFollowTheProbeAndVisionKindsStayAvailable() throws {
        let setup = try Catalog.create(at: packageURL)
        let id = try insertAsset(setup, name: "Anchor.dng")
        let session = CatalogSession()
        session.remembersRecentLibrary = false
        try session.open(packageURL)
        session.selectOnly(id)
        XCTAssertEqual(session.anchorID, id)

        session.semanticAvailabilityProbeForTesting = { _ in
            [.sky: false, .hair: true, .skin: false, .teeth: false, .glasses: false]
        }
        session.refreshSemanticAvailability()
        waitUntil { session.semanticMatteAvailability != nil }

        let availability = try XCTUnwrap(session.semanticMatteAvailability)
        XCTAssertEqual(session.semanticMatteAvailabilityAssetID, id)
        XCTAssertEqual(availability[.sky], false)
        XCTAssertEqual(availability[.hair], true)
        XCTAssertEqual(availability[.skin], false)
        XCTAssertEqual(availability[.teeth], false)
        XCTAssertEqual(availability[.glasses], false)

        XCTAssertFalse(session.isSemanticKindAvailable(.sky))
        XCTAssertFalse(session.isSemanticKindAvailable(.skin))
        XCTAssertFalse(session.isSemanticKindAvailable(.glasses))
        XCTAssertTrue(session.isSemanticKindAvailable(.hair))
        // Vision kinds are not affected by the system-matte probe.
        XCTAssertTrue(session.isSemanticKindAvailable(.subject))
        XCTAssertTrue(session.isSemanticKindAvailable(.person))
    }

    func testProbeRunsOncePerAssetAndAgainAfterSwitching() throws {
        let setup = try Catalog.create(at: packageURL)
        let firstID = try insertAsset(setup, name: "First.dng")
        let secondID = try insertAsset(setup, name: "Second.dng")
        let session = CatalogSession()
        session.remembersRecentLibrary = false
        try session.open(packageURL)
        session.selectOnly(firstID)
        XCTAssertEqual(session.anchorID, firstID)

        let counter = ProbeCounter()
        session.semanticAvailabilityProbeForTesting = { url in
            _ = counter.increment()
            if url.lastPathComponent == "Second.dng" {
                return [.sky: true, .hair: false, .skin: false, .teeth: false, .glasses: false]
            }
            return [.sky: false, .hair: true, .skin: false, .teeth: false, .glasses: false]
        }

        session.refreshSemanticAvailability()
        waitUntil { session.semanticMatteAvailabilityAssetID == firstID }
        XCTAssertEqual(session.semanticMatteAvailabilityAssetID, firstID)
        XCTAssertEqual(session.semanticMatteAvailability?[.sky], false)
        XCTAssertEqual(counter.value, 1)

        // A second refresh on the same cached asset does not probe again.
        session.refreshSemanticAvailability()
        session.refreshSemanticAvailability()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(session.semanticAvailabilityProbes, 1)

        // Switching to another asset probes it and installs its own map.
        session.selectOnly(secondID)
        XCTAssertEqual(session.anchorID, secondID)
        session.refreshSemanticAvailability()
        waitUntil { session.semanticMatteAvailabilityAssetID == secondID }
        XCTAssertEqual(session.semanticMatteAvailabilityAssetID, secondID)
        XCTAssertGreaterThanOrEqual(counter.value, 2)
        XCTAssertEqual(session.semanticMatteAvailability?[.sky], true)
        XCTAssertEqual(session.semanticMatteAvailability?[.hair], false)
        XCTAssertTrue(session.isSemanticKindAvailable(.sky))
        XCTAssertFalse(session.isSemanticKindAvailable(.hair))
    }
}
