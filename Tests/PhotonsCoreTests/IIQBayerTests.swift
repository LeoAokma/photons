#if os(macOS)
import CoreImage
import XCTest
@testable import PhotonsCore

final class IIQBayerTests: XCTestCase {
    func testOnlyUprightIIQPreviewsSkipTheQuarterTurn() {
        let iiq = URL(fileURLWithPath: "portrait.IIQ")
        let dng = URL(fileURLWithPath: "portrait.dng")
        let portrait = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 3, height: 4))
        let landscape = portrait.oriented(.left)
        for turn in [ImageOrientation.left, .right] {
            XCTAssertEqual(RAWDecoder.uprightPreview(portrait, url: iiq, orientation: turn).extent.size, portrait.extent.size)
            XCTAssertEqual(RAWDecoder.uprightPreview(landscape, url: iiq, orientation: turn).extent.size, portrait.extent.size)
            XCTAssertEqual(RAWDecoder.uprightPreview(portrait, url: dng, orientation: turn).extent.size, landscape.extent.size)
        }
    }

    func testPortraitPreviewStrategiesKeepTheCameraRotation() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_IIQ_PORTRAIT"] else {
            throw XCTSkip("Set PHOTONS_TEST_IIQ_PORTRAIT to P0001633.IIQ")
        }
        let url = URL(fileURLWithPath: path)
        let decoder = try RAWDecoder()
        for strategy in PreviewStrategy.allCases {
            let preview = try XCTUnwrap(decoder.preview(url, maxPixelSize: 512, strategy: strategy))
            XCTAssertEqual(preview.orientation, .left)
            XCTAssertEqual(preview.pixelSize, CGSize(width: 384, height: 512))
        }
    }

    func testOrientationOnlyChangesTheInlineShort() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        // Little-endian TIFF with two IFD entries, next IFD and sample bytes.
        let data = Data([73, 73, 42, 0, 8, 0, 0, 0, 2, 0,
                         0, 1, 4, 0, 1, 0, 0, 0, 128, 0, 0, 0,
                         18, 1, 3, 0, 1, 0, 0, 0, 1, 0, 0, 0,
                         0, 0, 0, 0, 45, 67])
        for orientation in ImageOrientation.allCases {
            try data.write(to: url)
            try IIQBayer.writeOrientation(orientation, to: url, tiff: TIFFFile(data))
            var expected = data
            expected[30] = UInt8(orientation.rawValue)
            XCTAssertEqual(try Data(contentsOf: url), expected)
        }
        var malformed = data
        malformed[24] = 4 // LONG, not the helper's SHORT
        try malformed.write(to: url)
        XCTAssertThrowsError(try IIQBayer.writeOrientation(.left, to: url, tiff: TIFFFile(malformed)))
        XCTAssertEqual(try Data(contentsOf: url), malformed)
    }

    func testExistingPortraitCacheWithLostOrientationIsRebuilt() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_IIQ_PORTRAIT"] else {
            throw XCTSkip("Set PHOTONS_TEST_IIQ_PORTRAIT to P0001633.IIQ")
        }
        let source = URL(fileURLWithPath: path)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = IIQImageCache(root: root)
        let library = root.appendingPathComponent("test.photonslibrary")
        cache.activate(library: library)
        cache.register(source, library: library)
        try cache.withImageURL(for: source) { dng in
            XCTAssertEqual(RAWDecoder.imageIOOrientation(of: dng), 8)
            let tiff = try TIFFFile(Data(contentsOf: dng, options: .alwaysMapped))
            try IIQBayer.writeOrientation(.up, to: dng, tiff: tiff)
            XCTAssertEqual(RAWDecoder.imageIOOrientation(of: dng), 1)
        }
        try cache.withImageURL(for: source) { dng in
            XCTAssertEqual(RAWDecoder.imageIOOrientation(of: dng), 8)
        }
    }

    func testRealIQ4UnpacksWithoutPublishingPartialFiles() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_IIQ"] else {
            throw XCTSkip("Set PHOTONS_TEST_IIQ to the IQ4 150MP sample")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dng = dir.appendingPathComponent("result.dng")
        try IIQBayer.convert(URL(fileURLWithPath: path), to: dng)
        XCTAssertEqual(CIRAWFilter(imageURL: dng)?.nativeSize, CGSize(width: 14204, height: 10652))
        XCTAssertEqual(CIRAWFilter(imageURL: dng)?.orientation, .up)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["result.dng"])
        let invalid = dir.appendingPathComponent("invalid.IIQ")
        try Data().write(to: invalid)
        let failed = dir.appendingPathComponent("failed.dng")
        XCTAssertThrowsError(try IIQBayer.convert(invalid, to: failed))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), ["result.dng", "invalid.IIQ"])
    }
}
#endif
