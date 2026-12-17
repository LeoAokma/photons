import XCTest
import CoreGraphics
import ImageIO
import GRDB
@testable import PhotonsCatalog

/// 664 — parallel SHA-256 prefetch window inside a strictly serial import loop.
final class ImportParallelHash664Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-664-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func newLibrary(_ name: String) throws -> Catalog {
        try Catalog.create(at: workDir.appendingPathComponent("\(name).\(LibraryLayout.packageExtension)"))
    }

    private func makeJPEG(at url: URL, seed: Int) throws {
        let w = 16, h = 12
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            pixels[i * 4] = UInt8((i &* 7 &+ seed &* 13) & 0xFF)
            pixels[i * 4 + 1] = UInt8((i &* 3 &+ seed &* 29) & 0xFF)
            pixels[i * 4 + 2] = UInt8((i &+ seed) & 0xFF)
            pixels[i * 4 + 3] = 255
        }
        let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw XCTSkip("cannot write JPEG")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw XCTSkip("cannot finalize JPEG") }
    }

    private func outcome(in catalog: Catalog, filename: String) throws -> String? {
        try catalog.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT outcome FROM import_files WHERE source_path LIKE ? LIMIT 1",
                                arguments: ["%/" + filename])
        }
    }

    // MARK: 1. same rows as serial

    func testParallelPrefetchProducesSameRowsAsSerial() throws {
        let dir = workDir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<20 {
            try makeJPEG(at: dir.appendingPathComponent("file\(i).jpg"), seed: i + 1)
        }

        let serialCatalog = try newLibrary("serial")
        let serial = try ImportService(catalog: serialCatalog).run(
            sources: [dir], options: ImportOptions(hashPrefetchWindow: 0))
        let parallelCatalog = try newLibrary("parallel")
        let parallel = try ImportService(catalog: parallelCatalog).run(
            sources: [dir], options: ImportOptions(hashPrefetchWindow: 8))

        for summary in [serial, parallel] {
            XCTAssertEqual(summary.added, 20)
            XCTAssertEqual(summary.duplicate, 0)
            XCTAssertEqual(summary.failed, 0)
        }

        let serialAssets = try serialCatalog.assets(AssetFilter())
        let parallelAssets = try parallelCatalog.assets(AssetFilter())
        XCTAssertEqual(serialAssets.count, 20)
        XCTAssertEqual(parallelAssets.count, 20)
        XCTAssertEqual(try serialCatalog.stats().total, 20)
        XCTAssertEqual(try parallelCatalog.stats().total, 20)

        let serialByName = Dictionary(uniqueKeysWithValues: serialAssets.map { ($0.filename, $0) })
        let parallelByName = Dictionary(uniqueKeysWithValues: parallelAssets.map { ($0.filename, $0) })
        XCTAssertEqual(Set(serialByName.keys), Set(parallelByName.keys))
        for i in 0..<20 {
            let name = "file\(i).jpg"
            let sourceURL = dir.appendingPathComponent(name)
            let expected = try FileHasher.sha256(of: sourceURL)
            let a = try XCTUnwrap(serialByName[name])
            let b = try XCTUnwrap(parallelByName[name])
            XCTAssertEqual(a.contentHash, expected, name)
            XCTAssertEqual(b.contentHash, expected, name)
            XCTAssertEqual(a.contentHash, b.contentHash, name)
        }
    }

    // MARK: 2. duplicates inside one batch still dedupe

    func testDuplicateFilesWithinBatchStillDedupe() throws {
        let dir = workDir.appendingPathComponent("dup-src", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.jpg")
        let b = dir.appendingPathComponent("b.jpg")
        try makeJPEG(at: a, seed: 21)
        try FileManager.default.copyItem(at: a, to: b)
        try makeJPEG(at: dir.appendingPathComponent("c.jpg"), seed: 22)

        let serialCatalog = try newLibrary("dup-serial")
        let serial = try ImportService(catalog: serialCatalog).run(
            sources: [dir], options: ImportOptions(hashPrefetchWindow: 0))
        let parallelCatalog = try newLibrary("dup-parallel")
        let parallel = try ImportService(catalog: parallelCatalog).run(
            sources: [dir], options: ImportOptions(hashPrefetchWindow: 16))

        XCTAssertEqual(serial.added, 2)
        XCTAssertEqual(serial.duplicate, 1)
        XCTAssertEqual(parallel.added, serial.added)
        XCTAssertEqual(parallel.duplicate, serial.duplicate)
        XCTAssertEqual(try serialCatalog.assets(AssetFilter()).count, 2)
        XCTAssertEqual(try parallelCatalog.assets(AssetFilter()).count, 2)
        let serialB = try outcome(in: serialCatalog, filename: "b.jpg")
        let parallelB = try outcome(in: parallelCatalog, filename: "b.jpg")
        XCTAssertEqual(serialB, parallelB)
        XCTAssertEqual(serialB, ImportOutcome.duplicate.rawValue)
        XCTAssertEqual(parallelB, ImportOutcome.duplicate.rawValue)
    }

    // MARK: 3. clamping and zero-disables

    func testWindowClampsAndZeroDisables() throws {
        let dir = workDir.appendingPathComponent("clamp-src", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<3 {
            try makeJPEG(at: dir.appendingPathComponent("c\(i).jpg"), seed: 30 + i)
        }

        for (label, window) in [("neg", -5), ("huge", 9999), ("zero", 0)] {
            let catalog = try newLibrary("clamp-\(label)")
            let summary = try ImportService(catalog: catalog).run(
                sources: [dir], options: ImportOptions(hashPrefetchWindow: window))
            XCTAssertEqual(summary.added, 3, "window \(window)")
            XCTAssertEqual(summary.duplicate, 0, "window \(window)")
            XCTAssertEqual(summary.failed, 0, "window \(window)")
            XCTAssertEqual(try catalog.assets(AssetFilter()).count, 3, "window \(window)")
        }
    }
}
