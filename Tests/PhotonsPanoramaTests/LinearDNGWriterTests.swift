import XCTest
import Foundation
import CoreImage
import ImageIO
import PhotonsPanorama

final class LinearDNGWriterTests: XCTestCase {

    // MARK: - helpers

    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("linear-dng-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func linearContext() -> CIContext {
        CIContext(options: [.workingColorSpace: PanoramaEngine.linearSpace,
                            .cacheIntermediates: false])
    }

    private func makeImage(_ pixels: [Float], _ width: Int, _ height: Int) -> CIImage {
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(bitmapData: data, bytesPerRow: width * 16,
                       size: CGSize(width: width, height: height),
                       format: .RGBAf, colorSpace: PanoramaEngine.linearSpace)
    }

    private func decode(_ url: URL, context: CIContext) throws -> (width: Int, height: Int, rgba: [Float]) {
        let filter = try XCTUnwrap(CIRAWFilter(imageURL: url))
        filter.boostAmount = 0
        filter.boostShadowAmount = 0
        filter.isGamutMappingEnabled = false
        filter.sharpnessAmount = 0
        if filter.isLensCorrectionSupported { filter.isLensCorrectionEnabled = false }
        let output = try XCTUnwrap(filter.outputImage)
        let extent = output.extent
        let width = Int(extent.width)
        let height = Int(extent.height)
        var values = [Float](repeating: 0, count: width * height * 4)
        values.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(output, toBitmap: base, rowBytes: width * 16,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBAf, colorSpace: PanoramaEngine.linearSpace)
        }
        return (width, height, values)
    }

    private func mean(_ rgba: [Float], width: Int,
                      x: Range<Int>, y: Range<Int>) -> (Float, Float, Float) {
        var r: Double = 0, g: Double = 0, b: Double = 0
        var count = 0
        for row in y {
            for col in x {
                let i = (row * width + col) * 4
                r += Double(rgba[i])
                g += Double(rgba[i + 1])
                b += Double(rgba[i + 2])
                count += 1
            }
        }
        return (Float(r / Double(count)), Float(g / Double(count)), Float(b / Double(count)))
    }

    private func property(_ properties: [CFString: Any], _ name: String) -> Any? {
        if let value = properties[name as CFString] { return value }
        if let tiff = properties[kCGImagePropertyTIFFDictionary as CFString] as? [CFString: Any],
           let value = tiff[name as CFString] {
            return value
        }
        return nil
    }

    private func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    // MARK: - ①–③ compressed linear DNG round trip

    func testCompressedLinearDNGRoundTrip() throws {
        let dir = try temporaryDirectory()
        let url = dir.appendingPathComponent("linear-roundtrip.dng")
        let width = 512, height = 512
        var pixels = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                var r: Float = y < height / 2 ? 0.12 : 0.65
                var g: Float = Float(x) / Float(width - 1) * 0.5
                var b: Float = 0.2
                if x < 3 || y < 3 {
                    r = 0
                    g = 0
                    b = 0
                }
                pixels[i] = r
                pixels[i + 1] = g
                pixels[i + 2] = b
                pixels[i + 3] = 1
            }
        }
        let image = makeImage(pixels, width, height)
        let context = linearContext()

        let started = Date()
        try LinearDNGWriter.write(image: image, context: context, to: url)
        let elapsed = Date().timeIntervalSince(started)

        let bytes = try Data(contentsOf: url)
        let expectedRange = 1.0
        print("LINEAR_DNG_512 size=\(bytes.count) elapsed=\(elapsed)")

        // ① CGImageSource properties
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual((properties[kCGImagePropertyPixelWidth as CFString] as? NSNumber)?.intValue,
                       width)
        XCTAssertEqual((properties[kCGImagePropertyPixelHeight as CFString] as? NSNumber)?.intValue,
                       height)
        let bits = property(properties, "BitsPerSample") ?? properties["Depth" as CFString]
        if let number = bits as? NSNumber {
            XCTAssertEqual(number.intValue, 16)
        } else if let list = bits as? [NSNumber] {
            XCTAssertEqual(list.map(\.intValue), [16, 16, 16])
        } else {
            XCTFail("缺少 BitsPerSample: \(properties)")
        }
        XCTAssertEqual(intValue(property(properties, "PhotometricInterpretation")), 34892,
                       "properties=\(properties)")
        XCTAssertEqual(intValue(property(properties, "Compression")), 7,
                       "properties=\(properties)")

        // ② TIFF structure
        let reader = TIFFReader(bytes)
        let root = try XCTUnwrap(reader.parseIFD(offset: Int(reader.u32(4))))
        let subPointers = reader.longs(root[330])
        XCTAssertEqual(subPointers.count, 1)
        let sub = try XCTUnwrap(reader.parseIFD(offset: Int(subPointers[0])))
        XCTAssertEqual(reader.longs(sub[324]).count, 4)
        XCTAssertEqual(reader.longs(sub[325]).count, 4)

        // ③ BaselineExposure lives in IFD0 and equals log2(range).
        let baseline = try XCTUnwrap(reader.signedRationals(root[50730]).first)
        XCTAssertEqual(baseline, log2(expectedRange), accuracy: 1e-6)

        // Decoded pixels
        let decoded = try decode(url, context: context)
        XCTAssertEqual(decoded.width, width)
        XCTAssertEqual(decoded.height, height)
        let low = mean(decoded.rgba, width: width, x: 64..<192, y: 64..<192)
        let high = mean(decoded.rgba, width: width, x: 64..<192, y: 320..<448)
        XCTAssertEqual(low.0, 0.12, accuracy: 0.035)
        XCTAssertEqual(high.0, 0.65, accuracy: 0.04)
        XCTAssertEqual(low.2, 0.2, accuracy: 0.035)
        XCTAssertLessThan(bytes.count, width * height * 6)
    }

    // MARK: - highlight headroom through BaselineExposure

    func testDNGPreservesHighlightHeadroom() throws {
        let dir = try temporaryDirectory()
        let url = dir.appendingPathComponent("headroom.dng")
        let sourcePixel: [Float] = [2.5, 0.5, 0.2, 1]
        let one = makeImage(sourcePixel, 1, 1)
        let image = one.clampedToExtent().cropped(to: CGRect(x: 0, y: 0, width: 288, height: 260))
        let context = linearContext()
        try LinearDNGWriter.write(image: image, context: context, to: url)

        let reader = TIFFReader(try Data(contentsOf: url))
        let root = try XCTUnwrap(reader.parseIFD(offset: Int(reader.u32(4))))
        let baseline = try XCTUnwrap(reader.signedRationals(root[50730]).first)
        XCTAssertEqual(baseline, log2(2.5), accuracy: 1e-6)

        let decoded = try decode(url, context: context)
        XCTAssertEqual(decoded.width, 288)
        XCTAssertEqual(decoded.height, 260)
        let center = mean(decoded.rgba, width: decoded.width, x: 96..<192, y: 96..<164)
        XCTAssertEqual(center.0, 2.5, accuracy: 0.08)
        XCTAssertEqual(center.1, 0.5, accuracy: 0.03)
    }

    // MARK: - ④⑤ partial coverage normalization and transparent black

    func testDNGNormalizesPartialCoverage() throws {
        let dir = try temporaryDirectory()
        let url = dir.appendingPathComponent("coverage.dng")
        let width = 512, height = 256
        let target: (Float, Float, Float) = (0.6, 0.4, 0.25)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                if x < 128 {
                    // Premultiplied partial coverage: alpha 0.5, RGB = 0.5 * target.
                    pixels[i] = 0.5 * target.0
                    pixels[i + 1] = 0.5 * target.1
                    pixels[i + 2] = 0.5 * target.2
                    pixels[i + 3] = 0.5
                } else if x < 384 {
                    pixels[i] = target.0
                    pixels[i + 1] = target.1
                    pixels[i + 2] = target.2
                    pixels[i + 3] = 1
                } else {
                    // Uncovered: transparent black.
                    pixels[i] = 0
                    pixels[i + 1] = 0
                    pixels[i + 2] = 0
                    pixels[i + 3] = 0
                }
            }
        }
        let image = makeImage(pixels, width, height)
        let context = linearContext()
        try LinearDNGWriter.write(image: image, context: context, to: url)

        let decoded = try decode(url, context: context)
        let partial = mean(decoded.rgba, width: width, x: 32..<128, y: 32..<224)
        let full = mean(decoded.rgba, width: width, x: 192..<352, y: 32..<224)
        let uncovered = mean(decoded.rgba, width: width, x: 416..<480, y: 32..<224)

        XCTAssertEqual(partial.0, target.0, accuracy: 0.02)
        XCTAssertEqual(partial.1, target.1, accuracy: 0.02)
        XCTAssertEqual(partial.2, target.2, accuracy: 0.02)
        XCTAssertEqual(full.0, target.0, accuracy: 0.02)
        XCTAssertEqual(full.1, target.1, accuracy: 0.02)
        XCTAssertEqual(full.2, target.2, accuracy: 0.02)
        XCTAssertEqual(uncovered.0, 0, accuracy: 1.0 / 65535.0)
        XCTAssertEqual(uncovered.1, 0, accuracy: 1.0 / 65535.0)
        XCTAssertEqual(uncovered.2, 0, accuracy: 1.0 / 65535.0)

        // Continuity across the partial/full edge: 64-column averages on both sides must match.
        let leftEdge = mean(decoded.rgba, width: width, x: 64..<128, y: 32..<224)
        let rightEdge = mean(decoded.rgba, width: width, x: 128..<192, y: 32..<224)
        let tolerance = 2.0 / 65535.0
        XCTAssertLessThanOrEqual(abs(Double(leftEdge.0 - rightEdge.0)), tolerance)
        XCTAssertLessThanOrEqual(abs(Double(leftEdge.1 - rightEdge.1)), tolerance)
        XCTAssertLessThanOrEqual(abs(Double(leftEdge.2 - rightEdge.2)), tolerance)
    }

    // MARK: - ⑫⑬ manifest packet in XMP tag 700

    func testLinearDNGManifestRoundTrip() throws {
        let dir = try temporaryDirectory()
        let context = linearContext()
        var pixels = [Float](repeating: 0, count: 32 * 32 * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = 0.4
            pixels[i + 1] = 0.5
            pixels[i + 2] = 0.6
            pixels[i + 3] = 1
        }
        let image = makeImage(pixels, 32, 32)
        let manifest = Data(repeating: 0x41, count: 1024)

        let withManifest = dir.appendingPathComponent("manifest.dng")
        try LinearDNGWriter.write(image: image, context: context, to: withManifest,
                                  manifest: manifest)
        let reader = TIFFReader(try Data(contentsOf: withManifest))
        let root = try XCTUnwrap(reader.parseIFD(offset: Int(reader.u32(4))))
        let xmpData = try XCTUnwrap(root[700]?.data)
        let xmp = String(decoding: xmpData, as: UTF8.self)
        XCTAssertTrue(xmp.contains("photonsPano:Manifest"), "XMP=\(xmp)")
        let marker = try XCTUnwrap(xmp.range(of: "photonsPano:Manifest"))
        let rest = xmp[marker.upperBound...]
        let rawValue: Substring
        if let quoteStart = rest.firstIndex(of: "\""),
           let quoteEnd = rest[rest.index(after: quoteStart)...].firstIndex(of: "\"") {
            rawValue = rest[rest.index(after: quoteStart)..<quoteEnd]
        } else if let open = rest.firstIndex(of: ">"),
                  let close = rest[open...].firstIndex(of: "<") {
            rawValue = rest[rest.index(after: open)..<close]
        } else {
            XCTFail("XMP 中找不到 Manifest 值: \(xmp)")
            return
        }
        let value = String(rawValue)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#10;", with: "\n")
        XCTAssertTrue(value.hasPrefix("deflate:"), "packet 值应为 deflate 前缀：\(value.prefix(40))")
        XCTAssertEqual(PanoramaMetadataPacket.data(value), manifest)

        let withoutManifest = dir.appendingPathComponent("no-manifest.dng")
        try LinearDNGWriter.write(image: image, context: context, to: withoutManifest,
                                  manifest: nil)
        let reader2 = TIFFReader(try Data(contentsOf: withoutManifest))
        let root2 = try XCTUnwrap(reader2.parseIFD(offset: Int(reader2.u32(4))))
        XCTAssertNil(root2[700], "manifest 为 nil 时不应写 700 tag")
    }

    // MARK: - validation, cancellation, atomic output

    func testLinearDNGInvalidSizeAndCancellation() throws {
        let dir = try temporaryDirectory()
        let context = linearContext()
        var pixels = [Float](repeating: 0, count: 16 * 16 * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = 0.2
            pixels[i + 1] = 0.3
            pixels[i + 2] = 0.4
            pixels[i + 3] = 1
        }
        let image = makeImage(pixels, 16, 16)

        let cancelled = PanoramaCancellation()
        cancelled.cancel()
        let cancelledURL = dir.appendingPathComponent("cancelled.dng")
        XCTAssertThrowsError(try LinearDNGWriter.write(image: image, context: context,
                                                       to: cancelledURL,
                                                       cancellation: cancelled)) { error in
            XCTAssertTrue(error is CancellationError, "实际错误：\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledURL.path))

        let empty = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: 0, height: 10))
        let invalidURL = dir.appendingPathComponent("zero-width.dng")
        XCTAssertThrowsError(try LinearDNGWriter.write(image: empty, context: context,
                                                       to: invalidURL)) { error in
            XCTAssertTrue(error is PanoramaFailure, "实际错误：\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: invalidURL.path))
    }
}

// MARK: - tiny read-only TIFF parser for assertions

private struct TIFFValue {
    let type: UInt16
    let count: Int
    let data: Data
}

private struct TIFFReader {
    let data: Data

    init(_ data: Data) { self.data = data }

    func u16(_ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    func parseIFD(offset: Int) -> [Int: TIFFValue]? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let count = Int(u16(offset))
        guard offset + 2 + count * 12 + 4 <= data.count else { return nil }
        var result: [Int: TIFFValue] = [:]
        for index in 0..<count {
            let entry = offset + 2 + index * 12
            let tag = Int(u16(entry))
            let type = u16(entry + 2)
            let valueCount = Int(u32(entry + 4))
            let unit: Int
            switch type {
            case 1, 2, 6, 7: unit = 1
            case 3, 8: unit = 2
            case 4, 9, 11, 13: unit = 4
            case 5, 10, 12: unit = 8
            default: return nil
            }
            let length = valueCount * unit
            let start: Int
            if length <= 4 {
                start = entry + 8
            } else {
                start = Int(u32(entry + 8))
            }
            guard start >= 0, start + length <= data.count else { return nil }
            result[tag] = TIFFValue(type: type, count: valueCount,
                                    data: data.subdata(in: start..<start + length))
        }
        return result
    }

    func shorts(_ value: TIFFValue?) -> [UInt16] {
        guard let value, value.type == 3 else { return [] }
        return (0..<value.count).map { i in
            UInt16(value.data[i * 2]) | (UInt16(value.data[i * 2 + 1]) << 8)
        }
    }

    func longs(_ value: TIFFValue?) -> [UInt32] {
        guard let value, value.type == 4 else { return [] }
        return (0..<value.count).map { i in
            let o = i * 4
            return UInt32(value.data[o])
                | (UInt32(value.data[o + 1]) << 8)
                | (UInt32(value.data[o + 2]) << 16)
                | (UInt32(value.data[o + 3]) << 24)
        }
    }

    func signedRationals(_ value: TIFFValue?) -> [Double] {
        guard let value, value.type == 10 else { return [] }
        return (0..<value.count).map { i in
            let o = i * 8
            let n = Int32(bitPattern: UInt32(value.data[o])
                | (UInt32(value.data[o + 1]) << 8)
                | (UInt32(value.data[o + 2]) << 16)
                | (UInt32(value.data[o + 3]) << 24))
            let d = UInt32(value.data[o + 4])
                | (UInt32(value.data[o + 5]) << 8)
                | (UInt32(value.data[o + 6]) << 16)
                | (UInt32(value.data[o + 7]) << 24)
            return Double(n) / Double(d)
        }
    }
}
