import XCTest
import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import Metal
import PhotonsHDRMerge
import PhotonsCore
import PhotonsPanorama

final class HDRMergePipelineTests: XCTestCase {

    // MARK: - shared merge fixture

    private struct Shared {
        let root: URL
        let a: URL
        let b: URL
        let outDir: URL
        let outcome: HDRMergeService.Outcome
    }

    private static let sharedLock = NSLock()
    private static var sharedStorage: Shared?

    private static var packageRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/PhotonsHDRMergeTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // package root
    }

    private static func fixture(_ name: String) -> URL {
        packageRoot.appendingPathComponent("Tests/Fixtures/\(name)")
    }

    private static func temporaryDirectory(_ tag: String) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("hdr796-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func shared() throws -> Shared {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let existing = sharedStorage { return existing }
        let root = try temporaryDirectory("shared")
        let inputs = root.appendingPathComponent("inputs", isDirectory: true)
        let outDir = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let a = inputs.appendingPathComponent("hdr-bracket-a.dng")
        let b = inputs.appendingPathComponent("hdr-bracket-b.dng")
        try FileManager.default.copyItem(at: fixture("hdr-bracket-a.dng"), to: a)
        try FileManager.default.copyItem(at: fixture("hdr-bracket-b.dng"), to: b)
        let service = HDRMergeService()
        let outcome = try service.merge([a, b], outputDirectory: outDir)
        let shared = Shared(root: root, a: a, b: b, outDir: outDir, outcome: outcome)
        sharedStorage = shared
        return shared
    }

    override class func tearDown() {
        sharedLock.lock()
        let root = sharedStorage?.root
        sharedStorage = nil
        sharedLock.unlock()
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    // MARK: - small TIFF parser

    private struct TIFFReader {
        let data: Data

        func u16(_ offset: Int) -> UInt16 {
            UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }

        func u32(_ offset: Int) -> UInt32 {
            UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
        }

        func parseIFD(offset: Int) -> [UInt16: (type: UInt16, count: Int, valueOffset: UInt32, inline: Data)] {
            let count = Int(u16(offset))
            var result: [UInt16: (UInt16, Int, UInt32, Data)] = [:]
            for i in 0..<count {
                let base = offset + 2 + i * 12
                let tag = u16(base)
                let type = u16(base + 2)
                let n = Int(u32(base + 4))
                let value = u32(base + 8)
                let inline = data.subdata(in: base + 8..<base + 12)
                result[tag] = (type, n, value, inline)
            }
            return result
        }

        func long(_ entry: (type: UInt16, count: Int, valueOffset: UInt32, inline: Data)) -> UInt32 {
            if entry.count == 1 {
                return UInt32(entry.inline[0]) | (UInt32(entry.inline[1]) << 8)
                    | (UInt32(entry.inline[2]) << 16) | (UInt32(entry.inline[3]) << 24)
            }
            return u32(Int(entry.valueOffset))
        }

        func longs(_ entry: (type: UInt16, count: Int, valueOffset: UInt32, inline: Data)) -> [UInt32] {
            if entry.count == 1 {
                return [UInt32(entry.inline[0]) | (UInt32(entry.inline[1]) << 8)
                    | (UInt32(entry.inline[2]) << 16) | (UInt32(entry.inline[3]) << 24)]
            }
            return (0..<entry.count).map { u32(Int(entry.valueOffset) + $0 * 4) }
        }

        func signedRationals(_ entry: (type: UInt16, count: Int, valueOffset: UInt32, inline: Data)) -> [Double] {
            (0..<entry.count).map { i in
                let base = Int(entry.valueOffset) + i * 8
                let n = Int32(bitPattern: u32(base))
                let d = u32(base + 4)
                return Double(n) / Double(d)
            }
        }

        func string(_ entry: (type: UInt16, count: Int, valueOffset: UInt32, inline: Data)) -> String? {
            let raw: Data
            if entry.count <= 4 {
                raw = entry.inline.prefix(entry.count)
            } else {
                let base = Int(entry.valueOffset)
                guard base >= 0, base + entry.count <= data.count else { return nil }
                raw = data.subdata(in: base..<(base + entry.count))
            }
            var bytes = [UInt8](raw)
            while let last = bytes.last, last == 0 { bytes.removeLast() }
            return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
        }
    }

    private func rawEXIFTags(_ url: URL) throws -> (reader: TIFFReader, tags: [UInt16: (type: UInt16, count: Int, valueOffset: UInt32, inline: Data)])? {
        let reader = try readTIFF(url)
        let root = reader.parseIFD(offset: Int(reader.u32(4)))
        guard let pointer = root[34665] else { return nil }
        let offset = Int(reader.long(pointer))
        return (reader, reader.parseIFD(offset: offset))
    }

    private func readTIFF(_ url: URL) throws -> TIFFReader {
        TIFFReader(data: try Data(contentsOf: url))
    }

    private func property(_ properties: [CFString: Any], _ name: String) -> Any? {
        if let value = properties[name as CFString] { return value }
        if let tiff = properties[kCGImagePropertyTIFFDictionary as CFString] as? [String: Any],
           let value = tiff[name] {
            return value
        }
        return nil
    }

    private func exifDictionary(_ url: URL) throws -> [String: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (props[kCGImagePropertyExifDictionary as CFString] as? [String: Any]) ?? [:]
    }

    private func tiffDictionary(_ url: URL) throws -> [String: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (props[kCGImagePropertyTIFFDictionary as CFString] as? [String: Any]) ?? [:]
    }

    private func intValues(_ value: Any?) -> [Int] {
        if let number = value as? NSNumber { return [number.intValue] }
        if let list = value as? [NSNumber] { return list.map(\.intValue) }
        if let list = value as? [Any] { return list.compactMap { ($0 as? NSNumber)?.intValue } }
        if let string = value as? String { return Int(string).map { [$0] } ?? [] }
        return []
    }

    // MARK: - engine radiance (independent decode for W3/W8)

    private struct EXIFTriple {
        var exposureTime: Double?
        var iso: Double?
        var fNumber: Double?
    }

    private func readEXIFTriple(_ url: URL) throws -> EXIFTriple {
        let exif = try exifDictionary(url)
        let exposure = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue
        let fNumber = (exif[kCGImagePropertyExifFNumber as String] as? NSNumber)?.doubleValue
        let iso = intValues(exif[kCGImagePropertyExifISOSpeedRatings as String]).first.map(Double.init)
        return EXIFTriple(exposureTime: exposure, iso: iso, fNumber: fNumber)
    }

    private func engineFrame(_ url: URL) throws -> HDRMergeFrame {
        let decoder = try RAWDecoder()
        let raw = try decoder.decode(url)
        let img = raw.orientation == .up ? raw : raw.oriented()
        let w = img.width, h = img.height
        var rgb = [Float](repeating: 0, count: w * h * 3)
        img.rgba.withUnsafeBufferPointer { src in
            for p in 0..<(w * h) {
                let o = p * 4
                let t = p * 3
                for c in 0..<3 {
                    let v = Float(src[o + c])
                    rgb[t + c] = (v.isFinite && v < 0) ? 0 : v
                }
            }
        }
        let exif = try readEXIFTriple(url)
        return HDRMergeFrame(width: w, height: h, rgb: rgb,
                             exposureTime: exif.exposureTime,
                             iso: exif.iso,
                             fNumber: exif.fNumber)
    }

    private func engineRadiance(_ frames: [URL], options: HDRMergeEngineOptions) throws -> HDRMergeResult {
        let engineFrames = try frames.map { try engineFrame($0) }
        return try HDRMergeEngine().merge(engineFrames, options: options)
    }

    private func bilinearRadiance(_ r: [Float], width: Int, height: Int,
                                  x: Double, y: Double) -> (Float, Float, Float) {
        let cx = min(Double(width - 1), max(0, x))
        let cy = min(Double(height - 1), max(0, y))
        let x0 = Int(floor(cx)), y0 = Int(floor(cy))
        let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let fx = Float(cx - Double(x0)), fy = Float(cy - Double(y0))
        func sample(_ c: Int) -> Float {
            let a = r[(y0 * width + x0) * 3 + c]
            let b = r[(y0 * width + x1) * 3 + c]
            let d = r[(y1 * width + x0) * 3 + c]
            let e = r[(y1 * width + x1) * 3 + c]
            return (a * (1 - fx) + b * fx) * (1 - fy) + (d * (1 - fx) + e * fx) * fy
        }
        return (sample(0), sample(1), sample(2))
    }

    /// Compare the decoded output (scale 0.5) with the engine radiance at points in the middle.
    private func assertRadianceRoundTrip(output: URL, engine: HDRMergeResult, label: String) throws {
        let readback = try RAWDecoder().decodeForMeasurement(output, scale: 0.5)
        XCTAssertLessThanOrEqual(abs(readback.width - 1047), 1, "\(label) readback width")
        XCTAssertLessThanOrEqual(abs(readback.height - 887), 1, "\(label) readback height")

        let reader = try readTIFF(output)
        let root = reader.parseIFD(offset: Int(reader.u32(4)))
        let baselineExposure = root[50730].map { reader.signedRationals($0).first ?? 0 } ?? 0
        let beGain = pow(2.0, baselineExposure)

        let fractions: [(Double, Double)] = [
            (0.42, 0.42), (0.50, 0.42), (0.58, 0.42),
            (0.42, 0.50), (0.50, 0.50), (0.58, 0.50),
            (0.42, 0.58), (0.50, 0.58), (0.58, 0.58),
        ]
        var checked = 0
        var maxRatio = 0.0
        var minRatio = Double.infinity
        for (fx, fy) in fractions {
            let rx = Int((Double(readback.width) * fx).rounded())
            let ry = Int((Double(readback.height) * fy).rounded())
            let x = Double(rx) + 0.5, y = Double(ry) + 0.5
            let o = (ry * readback.width + rx) * 4
            let got = (Float(readback.rgba[o]), Float(readback.rgba[o + 1]), Float(readback.rgba[o + 2]))
            let fullX = x * Double(engine.width) / Double(readback.width) - 0.5
            let fullY = y * Double(engine.height) / Double(readback.height) - 0.5
            let exp = bilinearRadiance(engine.radiance, width: engine.width, height: engine.height,
                                       x: fullX, y: fullY)
            let pairs: [(Float, Float)] = [(got.0, exp.0), (got.1, exp.1), (got.2, exp.2)]
            for (g, e) in pairs {
                let diff = abs(Double(g - e))
                let rel = Double(abs(g - e)) / max(Double(abs(e)), 1e-6)
                if let ratio = e > 1e-4 ? Double(g) / Double(e) : nil {
                    maxRatio = max(maxRatio, ratio)
                    minRatio = min(minRatio, ratio)
                }
                XCTAssertTrue(diff <= 0.06 || rel <= 0.08,
                              "\(label) pixel (\(rx),\(ry)) got=\(g) expected=\(e) diff=\(diff) rel=\(rel)")
            }
            checked += 1
            if checked == 9 {
                print(String(format: "%@ radiance ratio range %.4f…%.4f BE=%.4f 2^BE=%.4f",
                             label, minRatio, maxRatio, baselineExposure, beGain))
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 5, "\(label) compared points")
        XCTAssertGreaterThanOrEqual(readback.width, 1)
    }

    // MARK: - W1 output naming and placement

    func testW1OutputNamingAndPlacement() throws {
        let shared = try Self.shared()
        let out = shared.outcome.output
        XCTAssertEqual(out.lastPathComponent, "hdr-bracket-a-merged.dng")
        XCTAssertEqual(out.deletingLastPathComponent().standardizedFileURL,
                       shared.outDir.standardizedFileURL)
        XCTAssertEqual(shared.outcome.metadataFrom, shared.a)
        XCTAssertEqual(shared.outcome.frameCount, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: - W2 DNG container tags

    func testW2DNGContainerTags() throws {
        let shared = try Self.shared()
        let out = shared.outcome.output
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual((properties[kCGImagePropertyPixelWidth as CFString] as? NSNumber)?.intValue, 2094)
        XCTAssertEqual((properties[kCGImagePropertyPixelHeight as CFString] as? NSNumber)?.intValue, 1774)
        let bits = property(properties, "BitsPerSample") ?? properties["Depth" as CFString]
        if let number = bits as? NSNumber {
            XCTAssertEqual(number.intValue, 16)
        } else if let list = bits as? [NSNumber] {
            XCTAssertEqual(list.map(\.intValue), [16, 16, 16])
        } else {
            XCTFail("缺少 BitsPerSample: \(properties)")
        }
        XCTAssertEqual((property(properties, "PhotometricInterpretation") as? NSNumber)?.intValue, 34892)
        XCTAssertEqual((property(properties, "Compression") as? NSNumber)?.intValue, 7)

        let reader = try readTIFF(out)
        let root = reader.parseIFD(offset: Int(reader.u32(4)))
        XCTAssertEqual(root[50717].map { reader.long($0) }, 65535)
        let subPointers = root[330].map { reader.longs($0) } ?? []
        XCTAssertEqual(subPointers.count, 1)
        let sub = reader.parseIFD(offset: Int(try XCTUnwrap(subPointers.first)))
        XCTAssertFalse(reader.longs(try XCTUnwrap(sub[324])).isEmpty, "SubIFD tile offsets missing")
        XCTAssertFalse(reader.longs(try XCTUnwrap(sub[325])).isEmpty, "SubIFD tile byte counts missing")
        XCTAssertEqual(shared.outcome.whiteLevel, 65535)
    }

    // MARK: - W3 radiance round trip

    func testW3RadianceRoundTrip() throws {
        let shared = try Self.shared()
        let engine = try engineRadiance([shared.a, shared.b], options: HDRMergeEngineOptions())
        try assertRadianceRoundTrip(output: shared.outcome.output, engine: engine, label: "W3")
    }

    // MARK: - W4 editable by default Develop

    private func srgbToLinear(_ value: Double) -> Double {
        if value <= 0.04045 { return value / 12.92 }
        return pow((value + 0.055) / 1.055, 2.4)
    }

    func testW4ReadbackIsEditableInRenderGraph() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let shared = try Self.shared()
        let readback = try RAWDecoder().decodeForMeasurement(shared.outcome.output, scale: 0.5)
        let graph = try RenderGraph(input: RenderInput(image: readback, identity: "hdr796-w4"))
        let options = RenderOptions(display: DisplayOptions(primaries: .sRGB, bitDepth: 8, headroom: 1),
                                    useCache: false, wantsPixels: true)
        let baseResult = try graph.render(EditModel(), options: options)
        let plusResult = try graph.render(EditModel(light: LightGroup(exposure: 1)), options: options)
        let base = try XCTUnwrap(baseResult.display)
        let plus = try XCTUnwrap(plusResult.display)
        XCTAssertEqual(base.width, plus.width)
        XCTAssertEqual(base.height, plus.height)

        let x0 = base.width * 35 / 100, x1 = base.width * 65 / 100
        let y0 = base.height * 35 / 100, y1 = base.height * 65 / 100
        var ratios: [Double] = []
        for y in stride(from: y0, to: y1, by: 2) {
            for x in stride(from: x0, to: x1, by: 2) {
                let o = (y * base.width + x) * 4
                let g0 = srgbToLinear(Double(base.rgba[o + 1]))
                let g1 = srgbToLinear(Double(plus.rgba[o + 1]))
                guard g0 >= 0.06, g0 <= 0.35, g1 >= 0.08, g1 <= 0.85 else { continue }
                ratios.append(g1 / g0)
                if ratios.count >= 64 { break }
            }
            if ratios.count >= 64 { break }
        }
        XCTAssertGreaterThanOrEqual(ratios.count, 9, "中部可用像素不足：\(ratios.count)")
        let sorted = ratios.sorted()
        let median = sorted[sorted.count / 2]
        print(String(format: "W4 ratio count=%d median=%.4f min=%.4f max=%.4f",
                     ratios.count, median, sorted.first ?? 0, sorted.last ?? 0))
        XCTAssertGreaterThanOrEqual(median, 1.7)
        XCTAssertLessThanOrEqual(median, 2.3)
        let inBand = ratios.filter { $0 >= 1.7 && $0 <= 2.3 }.count
        XCTAssertGreaterThanOrEqual(inBand, 9, "比值在 1.7…2.3 内的像素不足：\(inBand)")
    }

    // MARK: - W5 EXIF inheritance

    func testW5EXIFInheritance() throws {
        let shared = try Self.shared()
        let out = shared.outcome.output
        let srcExif = try exifDictionary(shared.a)
        let outExif = try exifDictionary(out)
        let srcTIFF = try tiffDictionary(shared.a)
        let outTIFF = try tiffDictionary(out)

        for key in [kCGImagePropertyExifDateTimeOriginal,
                    kCGImagePropertyExifSubsecTimeOriginal] {
            let original = try XCTUnwrap(srcExif[key as String] as? String, "source missing \(key)")
            let inherited = try XCTUnwrap(outExif[key as String] as? String, "output missing \(key)")
            XCTAssertEqual(inherited, original, "\(key)")
        }
        // ImageIO does not expose OffsetTimeOriginal for DNG properties; compare the raw Exif tags.
        let srcRaw = try XCTUnwrap(rawEXIFTags(shared.a))
        let outRaw = try XCTUnwrap(rawEXIFTags(out))
        let srcOffset = try XCTUnwrap(srcRaw.tags[36881].flatMap { srcRaw.reader.string($0) },
                                      "source missing OffsetTimeOriginal tag")
        let outOffset = try XCTUnwrap(outRaw.tags[36881].flatMap { outRaw.reader.string($0) },
                                      "output missing OffsetTimeOriginal tag")
        XCTAssertEqual(outOffset, srcOffset)
        let srcSubSec = try XCTUnwrap(srcRaw.tags[37521].flatMap { srcRaw.reader.string($0) })
        let outSubSec = try XCTUnwrap(outRaw.tags[37521].flatMap { outRaw.reader.string($0) })
        XCTAssertEqual(outSubSec, srcSubSec)
        XCTAssertEqual(outTIFF[kCGImagePropertyTIFFMake as String] as? String,
                       srcTIFF[kCGImagePropertyTIFFMake as String] as? String)
        XCTAssertEqual(outTIFF[kCGImagePropertyTIFFModel as String] as? String,
                       srcTIFF[kCGImagePropertyTIFFModel as String] as? String)
        XCTAssertEqual(outTIFF[kCGImagePropertyTIFFSoftware as String] as? String, "Photons HDR Merge")

        let exposure = try XCTUnwrap((outExif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue)
        XCTAssertEqual(exposure, 0.004, accuracy: 1e-5)
        let fNumber = try XCTUnwrap((outExif[kCGImagePropertyExifFNumber as String] as? NSNumber)?.doubleValue)
        XCTAssertEqual(fNumber, 6.3, accuracy: 0.01)
        XCTAssertTrue(intValues(outExif[kCGImagePropertyExifISOSpeedRatings as String]).contains(100),
                      "ISO=\(String(describing: outExif[kCGImagePropertyExifISOSpeedRatings as String]))")
        XCTAssertEqual(outExif[kCGImagePropertyExifLensModel as String] as? String,
                       srcExif[kCGImagePropertyExifLensModel as String] as? String)

        let rawComment = outExif[kCGImagePropertyExifUserComment as String]
        var comment: String?
        if let data = rawComment as? Data {
            let bytes = [UInt8](data)
            if bytes.count >= 8, String(bytes: bytes[0..<8], encoding: .ascii)?.hasPrefix("ASCII") == true {
                comment = String(bytes: bytes[8...], encoding: .utf8)
            } else {
                comment = String(data: data, encoding: .utf8)
            }
        } else if let string = rawComment as? String {
            comment = string.hasPrefix("ASCII") ? String(string.dropFirst(8)) : string
        }
        XCTAssertEqual(comment, "Photons HDR Merge", "UserComment raw=\(String(describing: rawComment))")

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyExifDictionary as CFString] != nil, true)
        XCTAssertEqual(outExif[kCGImagePropertyExifDateTimeOriginal as String] as? String,
                       outTIFF[kCGImagePropertyTIFFDateTime as String] as? String)
    }

    // MARK: - W6 manifest readback

    func testW6ManifestAndXMPNamespace() throws {
        let shared = try Self.shared()
        let out = shared.outcome.output
        let manifest = try XCTUnwrap(HDRMergePipeline.manifest(from: out))
        XCTAssertEqual(manifest.schema, 1)
        XCTAssertEqual(manifest.sources, ["hdr-bracket-a.dng", "hdr-bracket-b.dng"])
        XCTAssertEqual(manifest.referenceIndex, 1)
        XCTAssertEqual(manifest.metadataFrom, "hdr-bracket-a.dng")
        XCTAssertEqual(manifest.exposureEV.count, 2)
        XCTAssertGreaterThanOrEqual(manifest.exposureEV[0], -3.8)
        XCTAssertLessThanOrEqual(manifest.exposureEV[0], -2.2)
        XCTAssertEqual(manifest.exposureEV[1], 0, accuracy: 1e-6)
        XCTAssertEqual(manifest.deghost, "none")
        XCTAssertEqual(manifest.align, true)
        XCTAssertEqual(manifest.alignments.count, 2)
        XCTAssertEqual(manifest.engineVersion, "PhotonsHDRMerge/1")

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        let rawMeta = try XCTUnwrap(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
        let meta = try XCTUnwrap(CGImageMetadataCreateMutableCopy(rawMeta))
        _ = CGImageMetadataRegisterNamespaceForPrefix(
            meta, "https://photons.app/ns/hdrmerge/1.0/" as CFString, "photonsHDR" as CFString, nil)
        let value = try XCTUnwrap(CGImageMetadataCopyStringValueWithPath(
            meta, nil, "photonsHDR:Manifest" as CFString) as String?)
        let packet = try XCTUnwrap(PanoramaMetadataPacket.data(value))
        let json = String(decoding: packet, as: UTF8.self)
        XCTAssertFalse(json.contains("/Users/"), "manifest JSON 不得含绝对路径")
        XCTAssertFalse(json.contains("/private/"), "manifest JSON 不得含绝对路径")

        let xmpData = try XCTUnwrap(CGImageMetadataCreateXMPData(rawMeta, nil) as Data?)
        let xmp = String(decoding: xmpData, as: UTF8.self)
        XCTAssertTrue(xmp.contains("https://photons.app/ns/hdrmerge/1.0/"), "XMP namespace missing")
        XCTAssertTrue(xmp.contains("photonsHDR:Manifest"), "XMP manifest path missing")
        XCTAssertFalse(xmp.contains("photonsPano:Manifest"), "不得使用 photonsPano 前缀")
    }

    // MARK: - W7 exposure ratio

    func testW7ExposureEV() throws {
        let shared = try Self.shared()
        let ev = shared.outcome.exposureEV
        XCTAssertEqual(ev.count, 2)
        XCTAssertGreaterThanOrEqual(ev[0], -3.8)
        XCTAssertLessThanOrEqual(ev[0], -2.2)
        XCTAssertLessThan(abs(ev[1]), 1e-6)
        print(String(format: "W7 exposureEV[0]=%.4f exposureEV[1]=%.6f", ev[0], ev[1]))
    }

    // MARK: - W8 deghost plumbing

    func testW8DeghostHigh() throws {
        let shared = try Self.shared()
        let outDir = shared.root.appendingPathComponent("w8-out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        var options = HDRMergeEngineOptions()
        options.deghost = .high
        let result = try HDRMergePipeline.merge([shared.a, shared.b],
                                                outputDirectory: outDir,
                                                options: options)
        let manifest = try XCTUnwrap(HDRMergePipeline.manifest(from: result.output))
        XCTAssertEqual(manifest.deghost, "high")

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(result.output as CFURL, nil))
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual((properties[kCGImagePropertyPixelWidth as CFString] as? NSNumber)?.intValue, 2094)
        XCTAssertEqual((properties[kCGImagePropertyPixelHeight as CFString] as? NSNumber)?.intValue, 1774)
        XCTAssertEqual((property(properties, "PhotometricInterpretation") as? NSNumber)?.intValue, 34892)
        let engine = try engineRadiance([shared.a, shared.b], options: options)
        try assertRadianceRoundTrip(output: result.output, engine: engine, label: "W8")
    }

    // MARK: - W9 align off

    func testW9AlignOff() throws {
        let shared = try Self.shared()
        let outDir = shared.root.appendingPathComponent("w9-out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        var options = HDRMergeEngineOptions()
        options.align = false
        let result = try HDRMergePipeline.merge([shared.a, shared.b],
                                                outputDirectory: outDir,
                                                options: options)
        let manifest = try XCTUnwrap(HDRMergePipeline.manifest(from: result.output))
        XCTAssertFalse(manifest.align)
        XCTAssertEqual(manifest.alignments.count, 2)
        for alignment in manifest.alignments {
            XCTAssertEqual(alignment.model, "identity")
            XCTAssertEqual(alignment.inliers, 0)
        }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(result.output as CFURL, nil))
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual((properties[kCGImagePropertyPixelWidth as CFString] as? NSNumber)?.intValue, 2094)
        XCTAssertEqual((property(properties, "PhotometricInterpretation") as? NSNumber)?.intValue, 34892)
    }

    // MARK: - W10 service error codes

    func testW10ServiceErrorCodesAndCompatibility() throws {
        let shared = try Self.shared()
        let service = HDRMergeService()
        XCTAssertTrue(service.isAvailable)
        XCTAssertEqual(HDRMergeService.mergeableExtensions, ["dng"])

        XCTAssertThrowsError(try service.merge([shared.a])) { error in
            guard case HDRMergeService.Failure.notEnoughFrames(let n) = error else {
                return XCTFail("expected notEnoughFrames, got \(error)")
            }
            XCTAssertEqual(n, 1)
            XCTAssertEqual((error as? HDRMergeService.Failure)?.code, "not_enough_frames")
        }

        let missing = shared.root.appendingPathComponent("missing.dng")
        XCTAssertThrowsError(try service.merge([missing, shared.b])) { error in
            guard case HDRMergeService.Failure.unreadable = error else {
                return XCTFail("expected unreadable, got \(error)")
            }
            XCTAssertEqual((error as? HDRMergeService.Failure)?.code, "io_error")
        }

        let temp = try Self.temporaryDirectory("w10")
        addTeardownBlock { try? FileManager.default.removeItem(at: temp) }
        let small1 = temp.appendingPathComponent("small-1.dng")
        let small2 = temp.appendingPathComponent("small-2.dng")
        try FileManager.default.copyItem(at: Self.fixture("small-rggb.dng"), to: small1)
        try FileManager.default.copyItem(at: Self.fixture("small-rggb.dng"), to: small2)
        XCTAssertThrowsError(try service.merge([small1, small2],
                                              outputDirectory: URL(fileURLWithPath: "/dev/null/x"))) { error in
            guard case HDRMergeService.Failure.cannotWrite = error else {
                return XCTFail("expected cannotWrite, got \(error)")
            }
            XCTAssertEqual((error as? HDRMergeService.Failure)?.code, "write_failed")
        }

        let mismatch = try service.compatibilityIssue([small1, shared.a])
        let reason = try XCTUnwrap(mismatch)
        XCTAssertTrue(reason.contains("无法合并") || reason.contains("尺寸"), "reason=\(reason)")
        let nilIssue = try service.compatibilityIssue([shared.a, shared.b])
        XCTAssertNil(nilIssue)

        let base = temp.appendingPathComponent("L1030664.dng")
        let first = HDRMergeService.uniqueURL(base: base, in: temp)
        XCTAssertEqual(first.lastPathComponent, "L1030664-merged.dng")
        try Data().write(to: first)
        let second = HDRMergeService.uniqueURL(base: base, in: temp)
        XCTAssertEqual(second.lastPathComponent, "L1030664-merged-2.dng")
        try Data().write(to: second)
        let third = HDRMergeService.uniqueURL(base: base, in: temp)
        XCTAssertEqual(third.lastPathComponent, "L1030664-merged-3.dng")
    }

    // MARK: - W11 service outcome and override seam

    func testW11ServiceSuccessOutcome() throws {
        let shared = try Self.shared()
        let outcome = shared.outcome
        XCTAssertEqual(outcome.frameCount, 2)
        XCTAssertEqual(outcome.whiteLevel, 65535)
        XCTAssertEqual(outcome.metadataFrom, shared.a)
        XCTAssertEqual(outcome.reference, shared.b)
        XCTAssertEqual(outcome.exposureEV.count, 2)
        XCTAssertEqual(outcome.width, 2094)
        XCTAssertEqual(outcome.height, 1774)
        XCTAssertGreaterThan(outcome.bytes, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outcome.output.path))
        XCTAssertFalse(outcome.report.isEmpty)
        for line in outcome.report where line.hasPrefix("decode ") {
            print("W11 \(line)")
        }
    }

    private final class Recorder: @unchecked Sendable {
        var deghost: HDRMergeDeghost?
        var progressLines: [String] = []
    }

    func testW11MergeOverrideSeam() throws {
        let service = HDRMergeService()
        let recorder = Recorder()
        let output = URL(fileURLWithPath: "/tmp/hdr796-override-result.dng")
        let metadataFrom = URL(fileURLWithPath: "/tmp/fake-a.dng")
        let reference = URL(fileURLWithPath: "/tmp/fake-b.dng")
        service.mergeOverride = { frames, _, deghost, progress, _ in
            recorder.deghost = deghost
            progress?("override progress")
            return HDRMergeService.Outcome(output: output, width: 10, height: 20, bytes: 30,
                                           frameCount: frames.count, whiteLevel: 65535,
                                           metadataFrom: metadataFrom, reference: reference,
                                           exposureEV: [0, 1], report: ["override"])
        }
        var seenOutput: URL?
        let outcome = try service.merge(
            [URL(fileURLWithPath: "/tmp/fake-a.dng"), URL(fileURLWithPath: "/tmp/fake-b.dng")],
            outputDirectory: URL(fileURLWithPath: "/tmp/override-out"),
            deghost: .high,
            progress: { line in recorder.progressLines.append(line) },
            onOutput: { seenOutput = $0 })
        XCTAssertEqual(recorder.deghost, .high)
        XCTAssertEqual(outcome.output, output)
        XCTAssertEqual(seenOutput, output)
        XCTAssertEqual(recorder.progressLines, ["override progress"])
    }
}
