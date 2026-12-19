import XCTest
import CoreGraphics
import ImageIO
import PhotonsCore
@testable import PhotonsExport

/// 786 — TIFF compression options (ZIP / LZW / none / 8-bit JPEG, default ZIP).
final class TIFFCompressionTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-tiff-compression-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - fixtures

    private func image(width: Int = 96, height: Int = 64) -> DisplayImage {
        var rgba = [Float16](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = Float(x) / Float(width - 1)
                let v = Float(y) / Float(height - 1)
                let o = (y * width + x) * 4
                rgba[o] = Float16(0.05 + 0.85 * u)
                rgba[o + 1] = Float16(0.05 + 0.75 * v)
                rgba[o + 2] = Float16(0.10 + 0.60 * (u * 0.5 + v * 0.5))
                rgba[o + 3] = 1
            }
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 8)
    }

    private func hdrImage(width: Int = 32, height: Int = 24) -> DisplayImage {
        var display = [Float16](repeating: 1, count: width * height * 4)
        var linear = [Float16](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = Float(x) / Float(width - 1)
                let v = Float(y) / Float(height - 1)
                let o = (y * width + x) * 4
                display[o] = Float16(u)
                display[o + 1] = Float16(0.25 + v * 0.75)
                display[o + 2] = Float16(0.10 + u * 0.5)
                display[o + 3] = 1
                linear[o] = Float16(0.02 + u * 1.98)
                linear[o + 1] = Float16(0.02 + v * 0.9)
                linear[o + 2] = Float16(0.02 + u * 0.4)
                linear[o + 3] = 1
            }
        }
        return DisplayImage(width: width, height: height, rgba: display,
                            primaries: .sRGB, bitDepth: 8,
                            linear: LinearPixels(width: width, height: height, rgba: linear,
                                                 primaries: .sRGB))
    }

    private func url(_ name: String) -> URL { scratch.appendingPathComponent(name) }

    private func tiffCompressionTag(of url: URL) throws -> Int {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try tiffCompressionTag(of: source)
    }

    private func tiffCompressionTag(of data: Data) throws -> Int {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try tiffCompressionTag(of: source)
    }

    private func tiffCompressionTag(of source: CGImageSource) throws -> Int {
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?)
        let tiff = try XCTUnwrap(props[kCGImagePropertyTIFFDictionary] as? NSDictionary)
        let number = try XCTUnwrap(tiff[kCGImagePropertyTIFFCompression] as? NSNumber)
        return number.intValue
    }

    private func decodedRGBA16(_ url: URL) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let w = cg.width, h = cg.height
        var bytes = [UInt8](repeating: 0, count: w * h * 8)
        let space = cg.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                                | CGBitmapInfo.byteOrder16Little.rawValue)
        let ctx = try XCTUnwrap(CGContext(data: &bytes, width: w, height: h,
                                          bitsPerComponent: 16, bytesPerRow: w * 8,
                                          space: space, bitmapInfo: info.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return Data(bytes)
    }

    // MARK: - ① tag 259 for every mode + memory path

    func testTag259ForAllFourModesAndMemoryPath() throws {
        let picture = image()
        let expected: [(TIFFCompression, Int)] = [
            (.zip, 8), (.lzw, 5), (.uncompressed, 1), (.jpeg, 7),
        ]
        for (compression, tag) in expected {
            let out = url("\(compression.rawValue).tif")
            let options = ExportOptions(format: .tiff, quality: 0.9, bitDepth: 8,
                                        tiffCompression: compression)
            try Exporter.write(picture, to: out, options: options)
            let actual = try tiffCompressionTag(of: out)
            XCTAssertEqual(actual, tag, "\(compression.rawValue) must write tag 259 = \(tag)")
            print("786 tag259 · \(compression.rawValue) · file = \(actual)")
        }
        let memory = try Exporter.data(picture,
                                       options: ExportOptions(format: .tiff, bitDepth: 8,
                                                              tiffCompression: .zip))
        let memoryTag = try tiffCompressionTag(of: memory)
        XCTAssertEqual(memoryTag, 8, "in-memory TIFF ZIP path must write tag 259 = 8")
        print("786 tag259 · zip (memory) = \(memoryTag)")
    }

    // MARK: - ② lossless pixel parity and smaller files

    func testLosslessModesDecodeToIdenticalPixelsAndCompressSmaller() throws {
        let picture = image()
        var files: [TIFFCompression: (data: Data, pixels: Data)] = [:]
        for compression in [TIFFCompression.zip, .lzw, .uncompressed] {
            let out = url("lossless-\(compression.rawValue).tif")
            try Exporter.write(picture, to: out,
                               options: ExportOptions(format: .tiff, bitDepth: 16,
                                                      tiffCompression: compression))
            files[compression] = (try Data(contentsOf: out), try decodedRGBA16(out))
        }
        let zip = try XCTUnwrap(files[.zip])
        let lzw = try XCTUnwrap(files[.lzw])
        let none = try XCTUnwrap(files[.uncompressed])
        XCTAssertEqual(zip.pixels, none.pixels, "ZIP pixels must equal uncompressed pixels")
        XCTAssertEqual(lzw.pixels, none.pixels, "LZW pixels must equal uncompressed pixels")
        XCTAssertEqual(zip.pixels, lzw.pixels, "ZIP and LZW pixels must be identical")
        XCTAssertLessThan(zip.data.count, none.data.count, "ZIP must be smaller than uncompressed")
        XCTAssertLessThan(lzw.data.count, none.data.count, "LZW must be smaller than uncompressed")
        print("786 lossless · zip=\(zip.data.count) lzw=\(lzw.data.count)"
              + " none=\(none.data.count) bytes · pixels=\(none.pixels.count) equal")
    }

    // MARK: - ③ 8-bit / 30000 px JPEG eligibility

    func testJPEGIsEligibleOnlyFor8BitAndShortEdgeAndRejectedByWriter() throws {
        XCTAssertEqual(TIFFCompression.choices(bitDepth: 16, longEdge: 1000),
                       [.zip, .lzw, .uncompressed])
        XCTAssertEqual(TIFFCompression.choices(bitDepth: 8, longEdge: 40_000),
                       [.zip, .lzw, .uncompressed])
        XCTAssertEqual(TIFFCompression.choices(bitDepth: 8, longEdge: 1000),
                       TIFFCompression.allCases)
        XCTAssertEqual(TIFFCompression.choices(bitDepth: 8, longEdge: 30_000),
                       TIFFCompression.allCases)
        XCTAssertFalse(TIFFCompression.choices(bitDepth: 8, longEdge: 30_001).contains(.jpeg))

        var props: [CFString: Any] = [:]
        XCTAssertThrowsError(try TIFFCompression.jpeg.apply(to: &props, bitDepth: 16,
                                                            longEdge: 1000, quality: 0.9)) { error in
            XCTAssertTrue(error is TIFFCompressionError, "expected TIFFCompressionError, got \(error)")
            XCTAssertEqual(error.localizedDescription,
                           "JPEG 压缩仅支持 8 位、长边不超过 30000 像素")
        }

        let options = ExportOptions(format: .tiff, bitDepth: 16, tiffCompression: .jpeg)
        XCTAssertThrowsError(try Exporter.write(image(), to: url("bad-jpeg.tif"), options: options)) {
            XCTAssertTrue($0 is TIFFCompressionError, "write must reject 16-bit JPEG TIFF: \($0)")
        }
        XCTAssertThrowsError(try Exporter.data(image(), options: options)) {
            XCTAssertTrue($0 is TIFFCompressionError, "data must reject 16-bit JPEG TIFF: \($0)")
        }
    }

    // MARK: - ④ preset round trip and legacy default

    func testPresetRoundTripAndLegacyDefault() throws {
        let preset = ExportPreset(format: .tiff, tiffCompression: .lzw)
        let encoded = try JSONEncoder().encode(preset)
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(json.contains("tiffCompression"), json)
        let decoded = try JSONDecoder().decode(ExportPreset.self, from: encoded)
        XCTAssertEqual(decoded.tiffCompression, .lzw)
        XCTAssertEqual(preset.exportOptions.tiffCompression, preset.tiffCompression)
        print("786 preset json · \(json)")

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "tiffCompression")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let legacyDecoded = try JSONDecoder().decode(ExportPreset.self, from: legacy)
        XCTAssertEqual(legacyDecoded.tiffCompression, .zip,
                       "an old preset without the key must decode to ZIP")

        XCTAssertEqual(ExportOptions().tiffCompression, .zip)
        XCTAssertEqual(ExportPreset().tiffCompression, .zip)
        let defaultJSON = String(decoding: try ExportPreset(format: .tiff).data(), as: UTF8.self)
        XCTAssertFalse(defaultJSON.contains("tiffCompression"),
                       "the ZIP default must not change old preset bytes")
    }

    // MARK: - ⑤ HDR PQ TIFF path

    func testHDRTIFFUsesSelectedCompression() throws {
        let picture = hdrImage()
        for (compression, tag) in [(TIFFCompression.zip, 8), (.lzw, 5)] {
            let out = url("hdr-\(compression.rawValue).tif")
            let options = ExportOptions(format: .tiff, quality: 0.9, bitDepth: 16,
                                        hdr: HDRExport(enabled: true, kind: .pq),
                                        tiffCompression: compression)
            try Exporter.write(picture, to: out, options: options)
            let actual = try tiffCompressionTag(of: out)
            XCTAssertEqual(actual, tag, "HDR TIFF \(compression.rawValue) tag 259")
            print("786 hdr pq tiff · \(compression.rawValue) · tag = \(actual)")
        }
    }

    // MARK: - ⑥ source XMP compression must not override the encoder property

    func testSourceXMPCompressionDoesNotOverrideExportChoice() throws {
        let xmp = CGImageMetadataCreateMutable()
        var error: Unmanaged<CFError>?
        XCTAssertTrue(CGImageMetadataRegisterNamespaceForPrefix(
            xmp, "http://ns.adobe.com/tiff/1.0/" as CFString, "tiff" as CFString, &error))
        XCTAssertTrue(CGImageMetadataSetValueWithPath(
            xmp, nil, "tiff:Compression" as CFString, NSNumber(value: 5)))

        let source = SourceMetadata(xmp: xmp)
        let metadata = ExportMetadataContext(level: .all, source: source,
                                             edit: .neutral, embedXMP: true)
        let stripped = try XCTUnwrap(metadata.xmpMetadata(outputWidth: 96, outputHeight: 64,
                                                          format: .tiff))
        XCTAssertNil(XMPReadback.tag(stripped, "tiff:Compression"),
                     "xmpMetadata(format: .tiff) must drop the stale source compression tag")
        let untouched = try XCTUnwrap(metadata.xmpMetadata(outputWidth: 96, outputHeight: 64))
        XCTAssertNotNil(XMPReadback.tag(untouched, "tiff:Compression"),
                        "format: nil must keep the source packet untouched")

        let out = url("xmp-source.tif")
        try Exporter.write(image(), to: out,
                           options: ExportOptions(format: .tiff, bitDepth: 8,
                                                  tiffCompression: .zip),
                           metadata: metadata)
        XCTAssertEqual(try tiffCompressionTag(of: out), 8)
        let written = try XCTUnwrap(XMPReadback.metadata(of: out))
        XCTAssertEqual(XMPReadback.string(written, "crs:Version"), XMPNamespace.crsVersion,
                       "the XMP packet must really be embedded")
        let value = XMPReadback.string(written, "tiff:Compression")
        print("786 source xmp · readback tiff:Compression = \(value ?? "nil")")
        XCTAssertNotEqual(value, "5", "source XMP tag 259=5 must not win over ZIP")
        if let value { XCTAssertNotEqual(XMPReadback.double(written, "tiff:Compression"), 5) }
    }
}
