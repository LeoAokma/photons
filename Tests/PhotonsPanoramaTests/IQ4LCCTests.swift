#if os(macOS)
import Foundation
import XCTest
@testable import PhotonsCore
@testable import PhotonsPanorama

final class IQ4LCCTests: XCTestCase {
    private func sample() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_IIQ"] else {
            throw XCTSkip("Set PHOTONS_TEST_IIQ to P0007775.IIQ")
        }
        return URL(fileURLWithPath: path)
    }

    func testGrayPlateMeasurementCancellationAndApplication() throws {
        let url = try sample()
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: directory) }
        let store = LCCProfileStore(directory: directory)
        IIQBayer.discardAbandonedPlate()
        let cache = IIQImageCache.shared
        cache.activate(library: directory)
        cache.register(url, library: directory)
        var frame = try LCCCreationFrame(url: url)
        XCTAssertNotNil(frame.thumbnail)
        XCTAssertEqual(frame.source.size, CGSize(width: 14204, height: 10652))
        XCTAssertEqual(frame.source.sensor?.width, 53.4)
        XCTAssertEqual(frame.iso, 100)
        frame.shiftConfirmed = true
        func build(_ frame: LCCCreationFrame, token: PanoramaCancellation = .init()) throws -> LCCLensProfile {
            try LCCProfileBuilder.create(name: "IQ4 test", aperture: nil, notes: "", frames: [frame],
                                         sensorLongEdge: 53.4, sensorShortEdge: 40, cancellation: token)
        }
        let slot = IIQBayer.plateDirectory.appendingPathComponent("plate.dng")
        XCTAssertThrowsError(try build(frame, token: .init { fm.fileExists(atPath: slot.path) }))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: IIQBayer.plateDirectory.path), [])
        let profile = try build(frame)
        let capture = try XCTUnwrap(profile.captures.first)
        XCTAssertEqual(capture.filename, url.lastPathComponent)
        XCTAssertEqual(capture.grid.width, 192)
        XCTAssertEqual(capture.grid.height, 144)
        XCTAssertEqual(capture.grid.channels, ["R", "G1", "B", "G2"])
        XCTAssertEqual(capture.renderGrid?.channels, ["R", "G", "B"])
        XCTAssertEqual(capture.pixelWidth, 14204)
        XCTAssertEqual(capture.pixelHeight, 10652)
        let stored = try store.save(profile)
        let loaded = try store.load(profile.id)
        XCTAssertEqual(loaded.captures, profile.captures)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), [stored.lastPathComponent])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: IIQBayer.plateDirectory.path), [])
        XCTAssertNotNil(try LCCInspector.inspect(url).thumbnail)
        let files = fm.enumerator(at: cache.root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        XCTAssertFalse(files.contains { $0.pathExtension == "dng" }, "plates must never populate the library image cache")
        let plan = try LCCCorrectionEngine.single(scene: frame.source, profile: loaded, position: .zero, refine: false).plan
        try LCCCorrectionEngine.validatePreview(plan)
        XCTAssertNotNil(plan.whiteBalance)
        XCTAssertNotNil(plan.lccState?.cameraGains.first ?? nil)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: IIQBayer.plateDirectory.path), [])
        cache.activate(library: directory.appendingPathComponent("next"))
        print("IQ4 LCC: \(capture.grid.width)x\(capture.grid.height), profile \(try Data(contentsOf: stored).count) bytes, coverage \(plan.lccState?.coveredFraction ?? 0)")
    }

    func testTwoPlateConsumersShareOneTemporarySlot() throws {
        let url = try sample()
        let lock = NSLock()
        var active = 0, peak = 0, completed = 0
        DispatchQueue.concurrentPerform(iterations: 2) { _ in
            do {
                try IIQBayer.withTemporaryPlate(url) { dng in
                    lock.withLock { active += 1; peak = max(active, peak) }
                    defer { lock.withLock { active -= 1 } }
                    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dng.deletingLastPathComponent().path),
                                   [dng.lastPathComponent])
                    Thread.sleep(forTimeInterval: 0.02)
                    lock.withLock { completed += 1 }
                }
            } catch { XCTFail(error.localizedDescription) }
        }
        XCTAssertEqual(peak, 1)
        XCTAssertEqual(completed, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: IIQBayer.plateDirectory.path), [])
    }
}
#endif
