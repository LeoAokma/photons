import XCTest
import CoreGraphics
import PhotonsCatalog
import PhotonsCore
@testable import PhotonsUI

/// 620 — the thumbnail memory LRU charges real backing bytes, not a fixed 8 B/px.
/// An 8-bit JPEG-decoded display bitmap is 4 B/px; charging 8 B/px filled the 256 MB cache
/// at ~128 MB, halving the cells that fit.
final class ThumbnailMemoryCost620Tests: XCTestCase {

    private func makeRGBA8Image(width: Int, height: Int) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func makeFloat16Image(width: Int, height: Int) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder16Little.rawValue
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                              bitsPerComponent: 16, bytesPerRow: 0, space: space,
                                              bitmapInfo: bitmapInfo))
        context.setFillColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    func testCostEqualsActualBackingBytes() throws {
        let rg8 = try makeRGBA8Image(width: 200, height: 120)
        XCTAssertEqual(rg8.bytesPerRow, 800)
        let cost8 = ThumbnailProvider.memoryCost(for: rg8)
        print("620 8-bit RGBA 200x120 bytesPerRow=\(rg8.bytesPerRow) cost=\(cost8) old=\(200 * 120 * 8)")
        XCTAssertEqual(cost8, 800 * 120)
        XCTAssertEqual(cost8, 96_000)

        let float16 = try makeFloat16Image(width: 200, height: 120)
        let cost16 = ThumbnailProvider.memoryCost(for: float16)
        print("620 16-bit float 200x120 bytesPerRow=\(float16.bytesPerRow) cost=\(cost16)")
        XCTAssertEqual(cost16, float16.bytesPerRow * float16.height)
        XCTAssertEqual(float16.bytesPerRow, 200 * 8)
        XCTAssertEqual(cost16, 200 * 120 * 8)
    }

    func testRememberChargesActualBytes() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("photons-620-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = try ThumbnailCache(root: root)
        let provider = ThumbnailProvider(cache: cache)
        let image = try makeRGBA8Image(width: 200, height: 120)
        let key = ThumbKey(contentHash: "h620", tier: .t256, pipeline: .preview,
                           recipeDigest: ThumbRecipe.placeholderDigest)
        let display = ImageSize(width: 200, height: 120)
        provider.remember(image, for: key, display: display)
        XCTAssertNotNil(provider.memoryImage(for: key, display: display))
        print("620 memoryTotalCost=\(provider.memoryTotalCost)")
        XCTAssertEqual(provider.memoryTotalCost, 96_000)
    }
}
