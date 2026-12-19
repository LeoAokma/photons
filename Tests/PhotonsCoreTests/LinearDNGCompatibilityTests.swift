import XCTest
import Foundation
import CoreImage
@testable import PhotonsCore

final class LinearDNGCompatibilityTests: XCTestCase {

    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("linear-dng-compat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func linearContext() -> CIContext {
        CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                            .cacheIntermediates: false])
    }

    private func decodePixels(_ url: URL, context: CIContext) throws -> (width: Int, height: Int, rgba: [Float]) {
        let filter = try XCTUnwrap(CIRAWFilter(imageURL: url))
        filter.boostAmount = 0
        filter.boostShadowAmount = 0
        filter.isGamutMappingEnabled = false
        filter.sharpnessAmount = 0
        if filter.isLensCorrectionSupported { filter.isLensCorrectionEnabled = false }
        let image = try XCTUnwrap(filter.outputImage)
        let extent = image.extent
        let width = Int(extent.width)
        let height = Int(extent.height)
        var values = [Float](repeating: 0, count: width * height * 4)
        values.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(image, toBitmap: base, rowBytes: width * 16,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
        }
        return (width, height, values)
    }

    // MARK: - ⑧–⑪ lossless retile preserves pixels and shrinks strips

    func testLosslessRetilePreservesPixelsIncludingPartialTiles() throws {
        let dir = try temporaryDirectory()
        let source = dir.appendingPathComponent("strips.dng")
        let output = dir.appendingPathComponent("tiles.dng")
        let width = 288, height = 260
        try stripFixture(width: width, height: height, rowsPerStrip: 100).write(to: source)

        try LinearDNGCompatibility.retile(source, to: output)

        let context = linearContext()
        let before = try decodePixels(source, context: context)
        let after = try decodePixels(output, context: context)
        XCTAssertEqual(before.width, width)
        XCTAssertEqual(before.height, height)
        XCTAssertEqual(after.width, width)
        XCTAssertEqual(after.height, height)
        XCTAssertEqual(before.rgba.count, after.rgba.count)
        let maxDifference = zip(before.rgba, after.rgba).map { abs($0 - $1) }.max() ?? 0
        print("LINEAR_DNG_RETILE maxDifference=\(maxDifference) source=\((try? Data(contentsOf: source).count) ?? 0) output=\((try? Data(contentsOf: output).count) ?? 0)")
        XCTAssertLessThan(maxDifference, 0.0001)
        XCTAssertLessThan(try Data(contentsOf: output).count,
                          try Data(contentsOf: source).count)

        // The retiled file is tiled LinearRaw with one IFD and no SubIFD pointer.
        let reader = TIFFReader(try Data(contentsOf: output))
        let root = try XCTUnwrap(reader.parseIFD(offset: Int(reader.u32(4))))
        XCTAssertEqual(reader.shorts(root[259]).first, 7)
        XCTAssertEqual(reader.shorts(root[262]).first, 34892)
        XCTAssertEqual(reader.longs(root[322]).first, 256)
        XCTAssertEqual(reader.longs(root[323]).first, 256)
        XCTAssertNil(root[330])
        XCTAssertNil(root[273])
        XCTAssertNil(root[278])
        XCTAssertNil(root[279])
    }

    // MARK: - ⑧–⑪ cache identity and source immutability

    func testCachedURLInvalidatesOnContentChangeAndPreservesSource() throws {
        let dir = try temporaryDirectory()
        let source = dir.appendingPathComponent("source.dng")
        let original = try stripFixture(width: 64, height: 48, rowsPerStrip: 24)
        try original.write(to: source)
        let before = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])

        let first = try LinearDNGCompatibility.cachedURL(for: source)
        addTeardownBlock { try? FileManager.default.removeItem(at: first) }
        let second = try LinearDNGCompatibility.cachedURL(for: source)
        XCTAssertEqual(first, second)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))

        let after = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        XCTAssertEqual(before.fileSize, after.fileSize)
        XCTAssertEqual(before.contentModificationDate, after.contentModificationDate)
        XCTAssertEqual(try Data(contentsOf: source), original)

        var changed = original
        changed.append(contentsOf: [0x00, 0x01, 0x02, 0x03])
        try changed.write(to: source)
        let third = try LinearDNGCompatibility.cachedURL(for: source)
        addTeardownBlock { try? FileManager.default.removeItem(at: third) }
        XCTAssertNotEqual(third, first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: third.path))
    }

    // MARK: - normal DNG stays untouched

    func testNormalDNGReturnsInitialAndMakesNoCache() throws {
        let dir = try temporaryDirectory()
        let source = dir.appendingPathComponent("normal.dng")
        try stripFixture(width: 64, height: 48, rowsPerStrip: 48).write(to: source)
        let initial = try XCTUnwrap(CIRAWFilter(imageURL: source))

        let cacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Photons/LinearDNG", isDirectory: true)
        func cacheEntries() -> Set<String> {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: cacheRoot.path)) ?? []
            return Set(names)
        }
        let before = cacheEntries()
        let result = try LinearDNGCompatibility.filter(for: source, initial: initial)
        XCTAssertTrue(result === initial, "正常 DNG 必须原样返回 initial")
        XCTAssertEqual(cacheEntries(), before, "正常 DNG 不应写入兼容缓存")
    }

    // MARK: - optional external Boston captures

    func testBostonCaptureOneDNGCompatibility() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_BOSTON_DIR"] else {
            throw XCTSkip("External Boston DNG fixtures not configured")
        }
        for name in ["B0000662_Panorama.dng", "B0000635_Panorama.dng"] {
            let source = URL(fileURLWithPath: path).appendingPathComponent(name)
            let before = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let image = try RAWDecoder().decode(source, options: DecodeOptions(scale: 0.05))
            XCTAssertGreaterThan(image.width, 1000)
            var r = 0.0, g = 0.0
            for i in stride(from: 0, to: image.rgba.count, by: 4) {
                r += Double(image.rgba[i])
                g += Double(image.rgba[i + 1])
            }
            XCTAssertGreaterThan(g, 0)
            XCTAssertLessThan(r / g, 1.6)
            XCTAssertGreaterThan(r / g, 0.4)
            let cached = try LinearDNGCompatibility.cachedURL(for: source)
            addTeardownBlock { try? FileManager.default.removeItem(at: cached) }
            print("DNG COMPATIBILITY", name, "source", before.fileSize ?? 0,
                  "cache", (try? cached.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0,
                  "decoded", image.width, image.height)
            let after = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            XCTAssertEqual(before.fileSize, after.fileSize)
            XCTAssertEqual(before.contentModificationDate, after.contentModificationDate)
        }
    }

    // MARK: - fixture builder

    private func stripFixture(width: Int, height: Int, rowsPerStrip: Int) throws -> Data {
        func le16(_ value: UInt16) -> Data {
            var v = value.littleEndian
            return Data(bytes: &v, count: 2)
        }
        func le32(_ value: UInt32) -> Data {
            var v = value.littleEndian
            return Data(bytes: &v, count: 4)
        }
        struct Tag {
            var type: UInt16
            var count: Int
            var data: Data
        }
        func shorts(_ values: [UInt16]) -> Tag {
            var data = Data()
            for value in values { data += le16(value) }
            return Tag(type: 3, count: values.count, data: data)
        }
        func longs(_ values: [UInt32]) -> Tag {
            var data = Data()
            for value in values { data += le32(value) }
            return Tag(type: 4, count: values.count, data: data)
        }
        func text(_ value: String) -> Tag {
            let data = Data((value + "\0").utf8)
            return Tag(type: 2, count: data.count, data: data)
        }
        func rationals(_ values: [Double], signed: Bool) -> Tag {
            var data = Data()
            for value in values {
                if signed {
                    let n = Int32((value * 1_000_000).rounded())
                    data += le32(UInt32(bitPattern: n))
                } else {
                    data += le32(UInt32((value * 1_000_000).rounded()))
                }
                data += le32(1_000_000)
            }
            return Tag(type: signed ? 10 : 5, count: values.count, data: data)
        }
        let stripCount = (height + rowsPerStrip - 1) / rowsPerStrip
        let matrix: [Double] = [
            3.2404542, -1.5371385, -0.4985314,
            -0.9692660, 1.8760108, 0.0415560,
            0.0556434, -0.2040259, 1.0572252
        ]
        var tags: [Int: Tag] = [
            254: longs([0]),
            256: longs([UInt32(width)]),
            257: longs([UInt32(height)]),
            258: shorts([16, 16, 16]),
            259: shorts([1]),
            262: shorts([34892]),
            277: shorts([3]),
            278: longs([UInt32(rowsPerStrip)]),
            273: longs([UInt32](repeating: 0, count: stripCount)),
            279: longs([UInt32](repeating: 0, count: stripCount)),
            284: shorts([1]),
            274: shorts([1]),
            271: text("Photons"),
            272: text("Linear Panorama"),
            50706: Tag(type: 1, count: 4, data: Data([1, 4, 0, 0])),
            50707: Tag(type: 1, count: 4, data: Data([1, 3, 0, 0])),
            50708: text("Photons Linear Panorama"),
            50717: longs([65535, 65535, 65535]),
            50778: shorts([21]),
            50728: rationals([1, 1, 1], signed: false),
            50721: rationals(matrix, signed: true),
            50730: rationals([0], signed: true),
        ]

        func align4(_ value: Int) -> Int { (value + 3) & ~3 }
        func header() -> Data {
            let sorted = tags.sorted { $0.key < $1.key }
            let ifdSize = 2 + sorted.count * 12 + 4
            let payloadStart = align4(8 + ifdSize)
            var cursor = payloadStart
            var offsets: [Int: Int] = [:]
            for (tag, value) in sorted where value.data.count > 4 {
                offsets[tag] = cursor
                cursor = align4(cursor + value.data.count)
            }
            var out = Data()
            out.append(contentsOf: [0x49, 0x49, 0x2A, 0x00])
            out += le32(8)
            out += le16(UInt16(sorted.count))
            for (tag, value) in sorted {
                out += le16(UInt16(tag))
                out += le16(value.type)
                out += le32(UInt32(value.count))
                if value.data.count <= 4 {
                    out += value.data
                    out += Data(count: 4 - value.data.count)
                } else {
                    out += le32(UInt32(offsets[tag]!))
                }
            }
            out += le32(0)
            while out.count < payloadStart { out.append(0) }
            for (tag, value) in sorted where value.data.count > 4 {
                out += value.data
                while out.count % 4 != 0 { out.append(0) }
            }
            return out
        }

        let initialHeader = header()
        let dataStart = align4(initialHeader.count)
        var offsets: [UInt32] = []
        var counts: [UInt32] = []
        var cursor = dataStart
        for i in 0..<stripCount {
            let rows = min(rowsPerStrip, height - i * rowsPerStrip)
            let byteCount = rows * width * 6
            offsets.append(UInt32(cursor))
            counts.append(UInt32(byteCount))
            cursor += byteCount
        }
        tags[273] = longs(offsets)
        tags[279] = longs(counts)
        var result = header()
        while result.count < dataStart { result.append(0) }
        for y in 0..<height {
            for x in 0..<width {
                let r = UInt16(1000 + x * 100)
                let g = UInt16(2000 + y * 100)
                let b = UInt16(3000 + (x + y) * 50)
                result += le16(r)
                result += le16(g)
                result += le16(b)
            }
        }
        return result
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
            let start = length <= 4 ? entry + 8 : Int(u32(entry + 8))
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
}
