import XCTest
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import PhotonsPanorama

/// 814 / F128 — EXIF orientation 5–8 must not change the pixel focal length.
final class RotationPanoramaOrientationAudit814Tests: XCTestCase {

    private let width = 600
    private let height = 400
    private let focal35 = 24.0

    private var expectedLandscapeHFOV: Double {
        2.0 * atan(18.0 / focal35) * 180.0 / .pi
    }

    private var expectedLandscapeFocalPixels: Double {
        Double(width) / 2.0 / tan(expectedLandscapeHFOV * .pi / 360.0)
    }

    private func makeImage(orientation: Int, focal35: Double?, to url: URL) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4] = 96
            rgba[i * 4 + 1] = 128
            rgba[i * 4 + 2] = 160
            rgba[i * 4 + 3] = 255
        }
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL,
                                                         UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "RotationPanoramaOrientationAudit814Tests", code: 1)
        }
        var properties: [CFString: Any] = [
            kCGImagePropertyOrientation: NSNumber(value: orientation)
        ]
        if let focal35 = focal35 {
            properties[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifFocalLenIn35mmFilm: NSNumber(value: focal35)
            ] as CFDictionary
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "RotationPanoramaOrientationAudit814Tests", code: 2)
        }
    }

    private func effectiveFocalPixels(_ source: RotationPanoramaSource) -> Double {
        RotationPanoramaGeometry.focalPixels(width: source.width,
                                             hfovDegrees: source.initialHFOVDegrees)
    }

    // 复现/验收：orientation 5–8 与 orientation=1 的像素焦距不变；显示 HFOV 用旋转后宽度反算。
    func testOrientation5Through8PreservePixelFocalAndRecomputeDisplayHFOV() throws {
        let dir = RotationPanoramaTestSupport.tempDirectory()
        let referenceURL = dir.appendingPathComponent("orientation1.png")
        try makeImage(orientation: 1, focal35: focal35, to: referenceURL)
        let reference = try RotationPanoramaSource.read(url: referenceURL)
        XCTAssertTrue(reference.focalFromEXIF)
        XCTAssertEqual(reference.width, width)
        XCTAssertEqual(reference.height, height)
        XCTAssertEqual(reference.initialHFOVDegrees, expectedLandscapeHFOV, accuracy: 1e-9)
        XCTAssertEqual(effectiveFocalPixels(reference), expectedLandscapeFocalPixels, accuracy: 1e-6)
        XCTAssertEqual(reference.focalPixels, expectedLandscapeFocalPixels, accuracy: 1e-6)

        let displayWidth = height
        let displayHeight = width
        let expectedRotatedHFOV = RotationPanoramaGeometry.hfovDegrees(
            width: displayWidth, focalPixels: expectedLandscapeFocalPixels)

        for orientation in [5, 6, 7, 8] {
            let url = dir.appendingPathComponent("orientation\(orientation).png")
            try makeImage(orientation: orientation, focal35: focal35, to: url)
            let source = try RotationPanoramaSource.read(url: url)
            XCTAssertTrue(source.focalFromEXIF, "orientation \(orientation) 应识别 EXIF 焦距")
            XCTAssertEqual(source.width, displayWidth, "orientation \(orientation) 显示宽度")
            XCTAssertEqual(source.height, displayHeight, "orientation \(orientation) 显示高度")

            // 像素焦距是旋转不变量：必须与 orientation=1 相同，不能按交换后的宽度再缩放。
            XCTAssertEqual(source.focalPixels, reference.focalPixels, accuracy: 1e-6,
                           "orientation \(orientation) focalPixels 应保持不变")
            XCTAssertEqual(effectiveFocalPixels(source), reference.focalPixels, accuracy: 1e-6,
                           "orientation \(orientation) initialHFOV→focalPixels 应保持不变")

            // 显示 HFOV 由旋转后显示宽度 + 同一像素焦距反算。
            XCTAssertEqual(source.initialHFOVDegrees, expectedRotatedHFOV, accuracy: 1e-9,
                           "orientation \(orientation) 显示 HFOV 应按旋转后宽度计算")
            XCTAssertLessThan(source.initialHFOVDegrees, reference.initialHFOVDegrees)
            print("ORIENT814 orientation=\(orientation) width=\(source.width) height=\(source.height) focal=\(source.focalPixels) hfov=\(source.initialHFOVDegrees)")
        }
        print("ORIENT814 orientation=1 width=\(reference.width) height=\(reference.height) focal=\(reference.focalPixels) hfov=\(reference.initialHFOVDegrees)")
    }

    // 无 EXIF 焦距（fallback assumedHFOV）：仍按显示宽度解释语义，不受旋转交换影响。
    func testOrientation5Through8FallbackAssumedHFOVUsesDisplayWidth() throws {
        let dir = RotationPanoramaTestSupport.tempDirectory()
        let assumed = 65.0
        let expectedFocal = RotationPanoramaGeometry.focalPixels(width: height, hfovDegrees: assumed)
        for orientation in [5, 6, 7, 8] {
            let url = dir.appendingPathComponent("fallback\(orientation).png")
            try makeImage(orientation: orientation, focal35: nil, to: url)
            let source = try RotationPanoramaSource.read(url: url, assumedHFOVDegrees: assumed)
            XCTAssertFalse(source.focalFromEXIF)
            XCTAssertEqual(source.width, height)
            XCTAssertEqual(source.height, width)
            XCTAssertEqual(source.initialHFOVDegrees, assumed, accuracy: 1e-12)
            XCTAssertEqual(source.focalPixels, expectedFocal, accuracy: 1e-6)
            XCTAssertEqual(effectiveFocalPixels(source), expectedFocal, accuracy: 1e-6)
        }
    }

    // 源码持久化需保留不变量 focalPixels（含初始 HFOV）。
    func testSourceCodableRoundTripPreservesFocalPixels() throws {
        let dir = RotationPanoramaTestSupport.tempDirectory()
        let url = dir.appendingPathComponent("roundtrip6.png")
        try makeImage(orientation: 6, focal35: focal35, to: url)
        let source = try RotationPanoramaSource.read(url: url)
        let data = try JSONEncoder().encode(source)
        let decoded = try JSONDecoder().decode(RotationPanoramaSource.self, from: data)
        XCTAssertEqual(decoded.width, source.width)
        XCTAssertEqual(decoded.height, source.height)
        XCTAssertEqual(decoded.initialHFOVDegrees, source.initialHFOVDegrees, accuracy: 1e-12)
        XCTAssertEqual(decoded.focalPixels, source.focalPixels, accuracy: 1e-12)
        XCTAssertEqual(decoded.focalPixels, expectedLandscapeFocalPixels, accuracy: 1e-6)
        XCTAssertEqual(effectiveFocalPixels(decoded), expectedLandscapeFocalPixels, accuracy: 1e-6)
        XCTAssertEqual(decoded, source)
    }
}
