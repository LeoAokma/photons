import XCTest
import CoreGraphics
import ImageIO
import GRDB
@testable import PhotonsCatalog

/// 676 — prefetch window covers attrs + quickHash in addition to SHA-256.
final class ImportPrefetch676Tests: XCTestCase {

    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-676-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func newLibrary(_ name: String) throws -> Catalog {
        try Catalog.create(at: workDir.appendingPathComponent("\(name).\(LibraryLayout.packageExtension)"))
    }

    private func makeJPEG(at url: URL, seed: Int, width: Int = 16, height: Int = 12, padding: Int = 0) throws {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            pixels[i * 4] = UInt8((i &* 7 &+ seed &* 13) & 0xFF)
            pixels[i * 4 + 1] = UInt8((i &* 3 &+ seed &* 29) & 0xFF)
            pixels[i * 4 + 2] = UInt8((i &+ seed) & 0xFF)
            pixels[i * 4 + 3] = 255
        }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw XCTSkip("cannot write JPEG")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw XCTSkip("cannot finalize JPEG") }
        if padding > 0 {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(repeating: UInt8(truncatingIfNeeded: seed), count: padding))
        }
    }

    func testWindowPrefetchMatchesSerialAcrossImportAndReimport() throws {
        let dir = workDir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var firstURL: URL?
        for i in 0..<11 {
            let url = dir.appendingPathComponent("file\(String(format: "%02d", i)).jpg")
            try makeJPEG(at: url, seed: i + 1, width: 12 + i, height: 10 + i, padding: 37 * (i + 1))
            if i == 0 { firstURL = url }
        }
        try FileManager.default.copyItem(at: try XCTUnwrap(firstURL),
                                         to: dir.appendingPathComponent("file00-copy.jpg"))

        let serialCatalog = try newLibrary("serial")
        let parallelCatalog = try newLibrary("parallel")
        let serial = try ImportService(catalog: serialCatalog).run(
            sources: [dir], options: ImportOptions(hashPrefetchWindow: 0))
        let parallel = try ImportService(catalog: parallelCatalog).run(
            sources: [dir], options: ImportOptions(hashPrefetchWindow: 8))

        XCTAssertEqual(serial.total, parallel.total)
        XCTAssertEqual(serial.added, parallel.added)
        XCTAssertEqual(serial.duplicate, parallel.duplicate)
        XCTAssertEqual(serial.unchanged, parallel.unchanged)
        XCTAssertEqual(serial.moved, parallel.moved)
        XCTAssertEqual(serial.failed, parallel.failed)
        XCTAssertEqual(serial.added, 11)
        XCTAssertEqual(serial.duplicate, 1)
        XCTAssertEqual(serial.failed, 0)

        let serialAssets = try serialCatalog.assets(AssetFilter())
        let parallelAssets = try parallelCatalog.assets(AssetFilter())
        XCTAssertEqual(serialAssets.count, 11)
        XCTAssertEqual(parallelAssets.count, 11)
        let serialByName = Dictionary(uniqueKeysWithValues: serialAssets.map { ($0.filename, $0) })
        let parallelByName = Dictionary(uniqueKeysWithValues: parallelAssets.map { ($0.filename, $0) })
        XCTAssertEqual(Set(serialByName.keys), Set(parallelByName.keys))
        for (name, a) in serialByName {
            let b = try XCTUnwrap(parallelByName[name], name)
            XCTAssertNotEqual(a.id, b.id, name)
            XCTAssertEqual(a.contentHash, b.contentHash, name)
            XCTAssertEqual(a.size, b.size, name)
            XCTAssertEqual(a.mtime, b.mtime, name)
            XCTAssertEqual(a.quickHash, b.quickHash, name)
            XCTAssertEqual(a.rating, b.rating, name)
            XCTAssertEqual(a.cameraKey, b.cameraKey, name)
            XCTAssertEqual(a.filename, b.filename, name)
        }

        let serialAgain = try ImportService(catalog: serialCatalog).run(
            sources: [dir], options: ImportOptions(hashPrefetchWindow: 0))
        let parallelAgain = try ImportService(catalog: parallelCatalog).run(
            sources: [dir], options: ImportOptions(hashPrefetchWindow: 8))
        XCTAssertEqual(serialAgain.added, 0)
        XCTAssertEqual(parallelAgain.added, 0)
        XCTAssertEqual(serialAgain.unchanged, parallelAgain.unchanged)
        XCTAssertEqual(serialAgain.duplicate, parallelAgain.duplicate)
        XCTAssertEqual(serialAgain.failed, parallelAgain.failed)
    }

    func testPrefetchedAttrsDriveAssetFields() throws {
        let dir = workDir.appendingPathComponent("attrs-src", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let urls = (0..<3).map { dir.appendingPathComponent("attrs\($0).jpg") }
        for (i, url) in urls.enumerated() {
            try makeJPEG(at: url, seed: 40 + i, width: 14 + i * 3, height: 10 + i * 2, padding: 11 * (i + 1))
        }

        let catalog = try newLibrary("attrs")
        let summary = try ImportService(catalog: catalog).run(
            sources: [dir], options: ImportOptions(hashPrefetchWindow: 8))
        XCTAssertEqual(summary.added, 3)
        XCTAssertEqual(summary.failed, 0)

        let assets = try catalog.assets(AssetFilter())
        let byName = Dictionary(uniqueKeysWithValues: assets.map { ($0.filename, $0) })
        let fm = FileManager.default
        for url in urls {
            let asset = try XCTUnwrap(byName[url.lastPathComponent], url.lastPathComponent)
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            XCTAssertEqual(asset.size, size, url.lastPathComponent)
            XCTAssertEqual(asset.mtime, mtime, accuracy: 1e-6, url.lastPathComponent)
            XCTAssertEqual(asset.quickHash,
                           try? FileHasher.quickHash(of: url, size: size, mtime: mtime),
                           url.lastPathComponent)
            XCTAssertEqual(asset.contentHash,
                           try FileHasher.sha256(of: url),
                           url.lastPathComponent)
        }
    }
}
