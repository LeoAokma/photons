#if os(macOS)
import CoreImage
import Foundation
import XCTest
@testable import PhotonsCore
@testable import PhotonsPanorama

final class IQ4LCCTests: XCTestCase {
    func testIIQAspectRejectsStretchedRegistrationInputButAllowsPreviewRounding() throws {
        let portrait = CGSize(width: 10652, height: 14204)
        try LCCProfileBuilder.validateIIQAspect(CGSize(width: 1536, height: 2048), expected: portrait, name: "A.IIQ")
        for input in [CGSize.zero, CGSize(width: 2048, height: 1536), CGSize(width: 1800, height: 2048)] {
            XCTAssertThrowsError(try LCCProfileBuilder.validateIIQAspect(input, expected: portrait, name: "A.IIQ"))
        }
    }

    func testFivePortraitFramesRegisterAcrossTheHorizontalAxis() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_IIQ_STITCH"] else {
            throw XCTSkip("Set PHOTONS_TEST_IIQ_STITCH to the P0001633–1637 folder")
        }
        let directory = URL(fileURLWithPath: path)
        let urls = (1633...1637).map { directory.appendingPathComponent("P000\($0).IIQ") }
        let cache = IIQImageCache.shared
        let library = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        cache.activate(library: library)
        defer { cache.activate(library: library.appendingPathComponent("next")) }
        for url in urls { cache.register(url, library: library) }

        let engine = PanoramaEngine()
        let plan = try engine.analyze(urls: urls)
        XCTAssertTrue(plan.isRegistered)
        let preview = try XCTUnwrap(plan.preview)
        XCTAssertEqual(Double(preview.width) / Double(preview.height), 20996.0 / 14239.0, accuracy: 0.02)
        XCTAssertEqual(plan.sources.count, 5)
        for source in plan.sources {
            XCTAssertEqual(source.orientation, 8)
            XCTAssertEqual(source.size, CGSize(width: 10652, height: 14204))
        }
        // This sequence pans across the scene. Sideways pixels fitted into the same
        // portrait rectangles would move vertically instead.
        XCTAssertGreaterThan(plan.size.width, 19000)
        XCTAssertEqual(plan.size.height, 14204, accuracy: 300)
        let restored = try PanoramaSnapshot(plan: plan).plan()
        let output = try engine.renderComposite(restored, outputLongEdge: 1200)
        XCTAssertEqual(output.extent.width, 1200, accuracy: 1)
        XCTAssertEqual(output.extent.height, 1200 * plan.size.height / plan.size.width, accuracy: 1)
        XCTAssertNotNil(engine.context.createCGImage(output, from: output.extent))
        print("IQ4 portrait stitch", plan.size, plan.origins, output.extent.size)
    }

    func testPortraitOrientationSurvivesDevelopmentAndPlateConversion() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_IIQ_PORTRAIT"] else {
            throw XCTSkip("Set PHOTONS_TEST_IIQ_PORTRAIT to P0001633.IIQ")
        }
        let url = URL(fileURLWithPath: path)
        let frame = try LCCCreationFrame(url: url)
        let source = frame.source
        XCTAssertEqual(frame.thumbnail?.width, 240)
        XCTAssertEqual(frame.thumbnail?.height, 320)
        XCTAssertEqual(source.orientation, 8)
        XCTAssertEqual(source.size, CGSize(width: 10652, height: 14204))
        XCTAssertEqual(source.sensor?.width, 40)
        XCTAssertEqual(source.sensor?.height, 53.4)

        let cache = IIQImageCache.shared
        let library = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        cache.activate(library: library)
        defer { cache.activate(library: library.appendingPathComponent("next")) }
        cache.register(url, library: library)
        // Check the actual RAW output before the stitcher fits it to the planned rectangle.
        let filter = try XCTUnwrap(RAWDecoder.developmentFilter(for: url))
        XCTAssertEqual(filter.orientation.rawValue, 8)
        XCTAssertEqual(filter.outputImage?.extent.size, source.size)
        XCTAssertEqual(try ImageSourceDecoder.size(at: url), ImageSize(width: 10652, height: 14204))
        let raw = try LCCCameraPipeline.read(source, maxDimension: 512)
        XCTAssertEqual(raw.orientation, source.orientation)
        let preview = LCCCameraPipeline.cameraImage(raw)
        XCTAssertGreaterThan(preview.extent.height, preview.extent.width)
        try source.withPlateSource { plate in
            XCTAssertEqual(plate.orientation, source.orientation)
            XCTAssertEqual(plate.size, source.size)
        }
    }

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
