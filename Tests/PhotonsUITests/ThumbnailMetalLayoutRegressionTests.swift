import XCTest
import AppKit
import CoreGraphics
import Metal
import PhotonsCore
@testable import PhotonsUI

/// 788 — **the direct `texture.replace` upload must match the texture's pixel layout.**
///
/// `ThumbnailMetalSurface` uploads a CGImage verbatim when it looks like the HD thumbnail bitmap
/// (`bitsPerComponent == 16 && bitsPerPixel == 64`). That condition alone also matches payloads
/// that are *not* little-endian half-float RGBA in extended linear P3: an unsigned 16-bit integer
/// RGBA TIFF, a big-endian half-float image, or a bitmap in another colour space. Copying their
/// bytes into an `.rgba16Float` texture reinterprets them as half-floats — a 0.625 block reads back
/// as ~0 or a negative/garbage half value (black or corrupted cells).
///
/// The fixtures below build each layout explicitly, hand it to a real `ThumbnailEDRView`, read the
/// rendered `rgba16Float` texture back with `getBytes`, and inspect the centre 16×16 region.
final class ThumbnailMetalLayoutRegressionTests: XCTestCase {

    private let fixtureSize = 32
    private let display = ImageSize(width: 32, height: 32)

    // MARK: - fixtures

    private func linearSpace() throws -> CGColorSpace {
        try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
    }

    /// 16-bit unsigned integer RGBA, little-endian sample order, linear P3. Same geometry and value
    /// as the direct-upload bitmap, but no `.floatComponents`: these are integer samples.
    private func unsignedIntegerRGBA16Image(value: Double = 0.625) throws -> CGImage {
        let space = try linearSpace()
        let w = fixtureSize, h = fixtureSize
        let sample = UInt16(max(0, min(65535, (value * 65535).rounded())))
        var pixels = [UInt16](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = sample
            pixels[i + 1] = sample
            pixels[i + 2] = sample
            pixels[i + 3] = 65535
        }
        let bytes = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                                | CGBitmapInfo.byteOrder16Little.rawValue)
        return try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64,
                                     bytesPerRow: w * 8, space: space, bitmapInfo: info,
                                     provider: provider, decode: nil, shouldInterpolate: false,
                                     intent: .defaultIntent))
    }

    /// Half-float RGBA in extended linear P3 with the given endianness.
    private func halfFloatImage(value: Float = 0.625,
                                bigEndian: Bool,
                                alpha: CGImageAlphaInfo = .noneSkipLast) throws -> CGImage {
        let space = try linearSpace()
        let w = fixtureSize, h = fixtureSize
        let half = Float16(value).bitPattern
        let stored: UInt16 = bigEndian
            ? (half >> 8) | (half << 8)
            : half
        var pixels = [UInt16](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = stored
            pixels[i + 1] = stored
            pixels[i + 2] = stored
            pixels[i + 3] = Float16(1).bitPattern
        }
        let bytes = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let order = bigEndian ? CGBitmapInfo.byteOrder16Big.rawValue
                              : CGBitmapInfo.byteOrder16Little.rawValue
        let info = CGBitmapInfo(rawValue: alpha.rawValue
                                | CGBitmapInfo.floatComponents.rawValue
                                | order)
        return try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64,
                                     bytesPerRow: w * 8, space: space, bitmapInfo: info,
                                     provider: provider, decode: nil, shouldInterpolate: false,
                                     intent: .defaultIntent))
    }

    /// 8-bit sRGB grey 0.625 RGBA. Not 16/64, so it always takes the Core Image branch.
    private func eightBitSRGBImage(value: Double = 0.625) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let w = fixtureSize, h = fixtureSize
        let sample = UInt8(max(0, min(255, (value * 255).rounded())))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = sample
            pixels[i + 1] = sample
            pixels[i + 2] = sample
            pixels[i + 3] = 255
        }
        let bytes = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        return try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                                     bytesPerRow: w * 4, space: space, bitmapInfo: info,
                                     provider: provider, decode: nil, shouldInterpolate: false,
                                     intent: .defaultIntent))
    }

    // MARK: - harness (same shape as ThumbnailPQCellReadbackTests)

    private struct CenterStats {
        var rgbMean: Float
        var rgbPeak: Float
        var nonFinite: Int
    }

    @MainActor
    private func readback(_ image: CGImage, in window: NSWindow) throws -> CenterStats {
        let view = ThumbnailEDRView(cornerRadius: 0)
        view.frame = NSRect(x: 0, y: 0, width: display.width, height: display.height)
        window.contentView?.addSubview(view)
        view.image = image
        view.layoutSubtreeIfNeeded()

        let texture = try XCTUnwrap(view.renderForTesting(width: display.width, height: display.height),
                                    "the cell produced no texture")
        let w = texture.width, h = texture.height
        var out = [UInt16](repeating: 0, count: w * h * 4)
        out.withUnsafeMutableBytes { buffer in
            texture.getBytes(buffer.baseAddress!, bytesPerRow: w * 8,
                             from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        let x0 = max(0, (w - 16) / 2), x1 = min(w, x0 + 16)
        let y0 = max(0, (h - 16) / 2), y1 = min(h, y0 + 16)
        var sum: Float = 0, peak: Float = 0
        var nonFinite = 0, n = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * w + x) * 4
                for c in 0..<3 {
                    let v = Float(Float16(bitPattern: out[i + c]))
                    if v.isFinite {
                        sum += v
                        peak = max(peak, v)
                    } else {
                        nonFinite += 1
                    }
                    n += 1
                }
            }
        }
        view.removeFromSuperview()
        return CenterStats(rgbMean: n == 0 ? 0 : sum / Float(n), rgbPeak: peak,
                           nonFinite: nonFinite)
    }

    @MainActor
    private func withWindow(_ body: (NSWindow) throws -> Void) throws {
        let window = TestWindows.make(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        defer { window.close() }
        try body(window)
    }

    // MARK: - tests

    /// ① Unsigned 16-bit integer RGBA must not be copied verbatim into an `.rgba16Float` texture.
    @MainActor
    func testUnsignedIntegerRGBA16UsesColorManagedBranch() throws {
        guard ThumbnailMetalRenderer.shared.isAvailable else { throw XCTSkip("no Metal device") }
        let image = try unsignedIntegerRGBA16Image()
        XCTAssertFalse(image.bitmapInfo.contains(.floatComponents),
                       "fixture must be integer samples, not float components")
        try withWindow { window in
            let stats = try readback(image, in: window)
            print(String(format: "788 uint16 RGBA: mean %.4f peak %.4f nonFinite %d",
                         stats.rgbMean, stats.rgbPeak, stats.nonFinite))
            XCTAssertEqual(stats.nonFinite, 0)
            XCTAssertEqual(stats.rgbMean, 0.625, accuracy: 0.03,
                           "16-bit integer RGBA was read back as \(stats.rgbMean), not 0.625")
            XCTAssertLessThanOrEqual(stats.rgbPeak, 1.2,
                                     "16-bit integer bytes were reinterpreted as half-floats")
        }
    }

    /// ② Big-endian half-float bytes must go through Core Image (which honours the byte order).
    @MainActor
    func testBigEndianHalfFloatUsesColorManagedBranch() throws {
        guard ThumbnailMetalRenderer.shared.isAvailable else { throw XCTSkip("no Metal device") }
        let image = try halfFloatImage(bigEndian: true)
        XCTAssertEqual(image.byteOrderInfo, .order16Big)
        try withWindow { window in
            let stats = try readback(image, in: window)
            print(String(format: "788 big-endian half: mean %.4f peak %.4f nonFinite %d",
                         stats.rgbMean, stats.rgbPeak, stats.nonFinite))
            XCTAssertEqual(stats.nonFinite, 0)
            XCTAssertEqual(stats.rgbMean, 0.625, accuracy: 0.05,
                           "big-endian half-float was read back as \(stats.rgbMean), not 0.625")
        }
    }

    /// ③ The genuine little-endian half-float bitmap still takes the direct `replace` path (twice,
    /// to cover the shared Core Image context change). Value must match the fixture tightly.
    @MainActor
    func testLittleEndianHalfFloatStillTakesDirectUpload() throws {
        guard ThumbnailMetalRenderer.shared.isAvailable else { throw XCTSkip("no Metal device") }
        let image = try halfFloatImage(bigEndian: false)
        XCTAssertTrue(image.bitmapInfo.contains(.floatComponents))
        XCTAssertEqual(image.byteOrderInfo, .order16Little)
        try withWindow { window in
            for pass in 1...2 {
                let stats = try readback(image, in: window)
                print(String(format: "788 little-endian half pass %d: mean %.4f peak %.4f nonFinite %d",
                             pass, stats.rgbMean, stats.rgbPeak, stats.nonFinite))
                XCTAssertEqual(stats.nonFinite, 0)
                XCTAssertEqual(stats.rgbMean, 0.625, accuracy: 0.01,
                               "little-endian half-float pass \(pass) read \(stats.rgbMean), not 0.625")
            }
        }
    }

    /// ④ 8-bit sRGB payloads still take the Core Image branch and stay non-black.
    @MainActor
    func testEightBitSRGBStillUsesColorManagedBranch() throws {
        guard ThumbnailMetalRenderer.shared.isAvailable else { throw XCTSkip("no Metal device") }
        let image = try eightBitSRGBImage()
        try withWindow { window in
            let stats = try readback(image, in: window)
            print(String(format: "788 8-bit sRGB: mean %.4f peak %.4f nonFinite %d",
                         stats.rgbMean, stats.rgbPeak, stats.nonFinite))
            XCTAssertEqual(stats.nonFinite, 0)
            XCTAssertGreaterThan(stats.rgbMean, 0.2,
                                 "8-bit sRGB came back black (\(stats.rgbMean)) — CI branch lost .shaderWrite?")
            XCTAssertLessThanOrEqual(stats.rgbPeak, 1.2)
        }
    }
}
