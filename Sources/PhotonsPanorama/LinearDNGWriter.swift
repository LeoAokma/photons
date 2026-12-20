import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import PhotonsImageCodecs

/// Optional EXIF / root-string overrides for `LinearDNGWriter.write`. Every field defaults to nil;
/// nil keeps the pre-796 writer output byte for byte.
public struct LinearDNGWriterMetadata: Sendable {
    public var software: String?
    public var uniqueCameraModel: String?
    public var make: String?
    public var model: String?
    public var dateTime: String?
    public var dateTimeOriginal: String?
    public var offsetTimeOriginal: String?
    public var subSecTimeOriginal: String?
    public var exposureTime: Double?
    public var fNumber: Double?
    public var iso: Int?
    public var lensModel: String?
    public var userComment: String?

    public init() {}
}

/// XMP manifest namespace / prefix / path override for `LinearDNGWriter.write`.
public struct LinearDNGManifestField: Sendable {
    public var namespace: String
    public var prefix: String
    public var path: String

    public init(namespace: String, prefix: String, path: String) {
        self.namespace = namespace
        self.prefix = prefix
        self.path = path
    }
}

/// Writes a new, demosaiced 16-bit lossless linear DNG. The data is stored as 256×256 tile-compressed
/// lossless-JPEG samples in a LinearRaw SubIFD, with an sRGB preview in IFD0.
public enum LinearDNGWriter {
    public static func write(image: CIImage, context: CIContext, to url: URL,
                             manifest: Data? = nil,
                             cancellation: PanoramaCancellation = .init(),
                             progress: PanoramaEngine.Progress = { _ in },
                             manifestField: LinearDNGManifestField? = nil,
                             metadata: LinearDNGWriterMetadata? = nil) throws {
        try cancellation.check()

        let rawExtent = image.extent
        guard rawExtent.width.isFinite, rawExtent.height.isFinite,
              rawExtent.width >= 0, rawExtent.height >= 0,
              rawExtent.width < 1e12, rawExtent.height < 1e12 else {
            throw PanoramaFailure("线性 DNG 图像尺寸无效")
        }
        let width = Int(rawExtent.width)
        let height = Int(rawExtent.height)
        let pixelCount = Int64(width) * Int64(height)
        guard width > 0, height > 0, pixelCount > 0, pixelCount < 600_000_000 else {
            throw PanoramaFailure("线性 DNG 图像尺寸无效：\(width)×\(height)")
        }

        let translated: CIImage
        if rawExtent.origin != .zero {
            translated = image.transformed(by: CGAffineTransform(
                translationX: -rawExtent.origin.x, y: -rawExtent.origin.y))
        } else {
            translated = image
        }

        // Premultiplied RGB is normalized by accumulated alpha before any measurement or encoding.
        try cancellation.check()
        let covered = PanoramaEngine.normalizeCoverage(translated)

        // Full-frame maximum over RGB only (alpha is deliberately ignored).
        try cancellation.check()
        var maximum = [Float](repeating: 0, count: 4)
        let maxImage = covered.applyingFilter("CIAreaMaximum", parameters: [
            "inputExtent": CIVector(cgRect: covered.extent)
        ])
        maximum.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(maxImage, toBitmap: base, rowBytes: 16,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBAf, colorSpace: PanoramaEngine.linearSpace)
        }
        let r = Double(maximum[0])
        let g = Double(maximum[1])
        let b = Double(maximum[2])
        guard r.isFinite, g.isFinite, b.isFinite else {
            throw PanoramaFailure("线性 DNG 图像包含非有限像素值")
        }
        let range = max(1.0, max(r, max(g, b)))
        let baselineExposure = log2(range)
        let scaled = covered.applyingFilter("CIExposureAdjust", parameters: [
            "inputEV": -baselineExposure
        ])

        // IFD0 preview: hue-preserving SDR shoulder, long edge at most 512, 8-bit sRGB, alpha removed.
        try cancellation.check()
        let previewScale = min(1.0, 512.0 / Double(max(width, height)))
        let pw = max(1, Int(Double(width) * previewScale))
        let ph = max(1, Int(Double(height) * previewScale))
        let previewInput = covered.transformed(by: CGAffineTransform(scaleX: previewScale, y: previewScale))
        let previewImage = SDRProjection.image(previewInput)
        var rgba8 = [UInt8](repeating: 0, count: pw * ph * 4)
        rgba8.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(previewImage, toBitmap: base, rowBytes: pw * 4,
                           bounds: CGRect(x: 0, y: 0, width: pw, height: ph),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        var thumbnail = Data(count: pw * ph * 3)
        thumbnail.withUnsafeMutableBytes { dst in
            let out = dst.bindMemory(to: UInt8.self)
            for i in 0..<(pw * ph) {
                let src = i * 4
                let target = i * 3
                out[target] = rgba8[src]
                out[target + 1] = rgba8[src + 1]
                out[target + 2] = rgba8[src + 2]
            }
        }

        // Optional manifest goes into XMP tag 700. No other XMP field is written.
        try cancellation.check()
        var xmpData: Data?
        if let manifest {
            let field = manifestField ?? LinearDNGManifestField(
                namespace: "https://photons.app/ns/panorama/1.0/",
                prefix: "photonsPano",
                path: "photonsPano:Manifest")
            let metadata = CGImageMetadataCreateMutable()
            _ = CGImageMetadataRegisterNamespaceForPrefix(
                metadata,
                field.namespace as CFString,
                field.prefix as CFString,
                nil)
            _ = CGImageMetadataSetValueWithPath(
                metadata, nil, field.path as CFString,
                PanoramaMetadataPacket.string(manifest) as CFString)
            guard let xmp = CGImageMetadataCreateXMPData(metadata, nil) as Data? else {
                throw PanoramaFailure("无法生成线性 DNG 的 XMP 元数据")
            }
            xmpData = xmp
        }

        let tile = 256
        let nx = (width + tile - 1) / tile
        let ny = (height + tile - 1) / tile
        let tileCount = nx * ny
        var tileOffsets = [UInt32](repeating: 0, count: tileCount)
        var tileByteCounts = [UInt32](repeating: 0, count: tileCount)

        func u16(_ value: UInt16) -> Data { le16(value) }
        func u32(_ value: UInt32) -> Data { le32(value) }
        func shorts(_ tag: UInt16, _ values: [UInt16]) -> Entry {
            var data = Data()
            for value in values { data += u16(value) }
            return Entry(tag: tag, type: 3, count: UInt32(values.count), data: data)
        }
        func longs(_ tag: UInt16, _ values: [UInt32]) -> Entry {
            var data = Data()
            for value in values { data += u32(value) }
            return Entry(tag: tag, type: 4, count: UInt32(values.count), data: data)
        }
        func text(_ tag: UInt16, _ value: String) -> Entry {
            let data = Data((value + "\0").utf8)
            return Entry(tag: tag, type: 2, count: UInt32(data.count), data: data)
        }
        func bytes(_ tag: UInt16, _ value: Data) -> Entry {
            Entry(tag: tag, type: 1, count: UInt32(value.count), data: value)
        }
        func undef(_ tag: UInt16, _ value: Data) -> Entry {
            Entry(tag: tag, type: 7, count: UInt32(value.count), data: value)
        }
        func rationals(_ tag: UInt16, _ values: [Double], signed: Bool) -> Entry {
            var data = Data()
            for value in values { data += rationalBytes(value, signed: signed) }
            return Entry(tag: tag, type: signed ? 10 : 5, count: UInt32(values.count), data: data)
        }
        func floats(_ tag: UInt16, _ values: [Float]) -> Entry {
            var data = Data()
            for value in values { data += u32(value.bitPattern) }
            return Entry(tag: tag, type: 11, count: UInt32(values.count), data: data)
        }

        let colorMatrix1: [Double] = [
            3.2404542, -1.5371385, -0.4985314,
            -0.9692660, 1.8760108, 0.0415560,
            0.0556434, -0.2040259, 1.0572252
        ]
        let forwardMatrix1: [Double] = [
            0.4360747, 0.3850649, 0.1430804,
            0.2225045, 0.7168786, 0.0606169,
            0.0139322, 0.0971045, 0.7141733
        ]

        var rootEntries: [Entry] = [
            longs(254, [1]),
            longs(256, [UInt32(pw)]),
            longs(257, [UInt32(ph)]),
            shorts(258, [8, 8, 8]),
            shorts(259, [1]),
            shorts(262, [2]),
            text(271, "Photons"),
            text(272, "Photons Linear Panorama"),
            longs(273, [0]),
            shorts(274, [1]),
            shorts(277, [3]),
            longs(278, [UInt32(ph)]),
            longs(279, [UInt32(thumbnail.count)]),
            shorts(284, [1]),
            text(305, "Photons shift panorama"),
            longs(330, [0]),
            bytes(50706, Data([1, 4, 0, 0])),
            bytes(50707, Data([1, 3, 0, 0])),
            text(50708, "Photons Linear Panorama"),
            rationals(50714, [0, 0, 0], signed: false),
            longs(50717, [65535, 65535, 65535]),
            rationals(50718, [1, 1], signed: false),
            longs(50719, [0, 0]),
            longs(50720, [UInt32(width), UInt32(height)]),
            rationals(50721, colorMatrix1, signed: true),
            rationals(50728, [1, 1, 1], signed: false),
            rationals(50730, [baselineExposure], signed: true),
            shorts(50778, [21]),
            longs(50829, [0, 0, UInt32(height), UInt32(width)]),
            text(50936, "Photons Scene Linear"),
            floats(50940, [0, 0, 1, 1]),
            rationals(50964, forwardMatrix1, signed: true),
            longs(50970, [2]),
            rationals(51109, [0], signed: true),
            longs(51110, [1]),
        ]
        if let xmpData {
            rootEntries.append(bytes(700, xmpData))
        }

        var exifEntries: [Entry] = []
        if let metadata {
            func replaceText(tag: UInt16, value: String?) {
                guard let value else { return }
                rootEntries.removeAll { $0.tag == tag }
                rootEntries.append(text(tag, value))
            }
            replaceText(tag: 271, value: metadata.make)
            replaceText(tag: 272, value: metadata.model)
            replaceText(tag: 305, value: metadata.software)
            replaceText(tag: 50708, value: metadata.uniqueCameraModel)
            replaceText(tag: 306, value: metadata.dateTime)
            if let value = metadata.exposureTime {
                exifEntries.append(rationals(33434, [value], signed: false))
            }
            if let value = metadata.fNumber {
                exifEntries.append(rationals(33437, [value], signed: false))
            }
            if let value = metadata.iso {
                exifEntries.append(shorts(34855, [UInt16(clamping: value)]))
            }
            if let value = metadata.dateTimeOriginal {
                exifEntries.append(text(36867, value))
            }
            if let value = metadata.subSecTimeOriginal {
                // Spec §2.3 names 36868; EXIF standard SubSecTimeOriginal is 37521. Write both so
                // ImageIO (`SubsecTimeOriginal`) and raw-tag readers agree on the value.
                exifEntries.append(text(36868, value))
                exifEntries.append(text(37521, value))
            }
            if let value = metadata.offsetTimeOriginal {
                exifEntries.append(text(36881, value))
            }
            if let value = metadata.userComment {
                exifEntries.append(undef(37510, Data("ASCII\0\0\0".utf8) + Data(value.utf8)))
            }
            if let value = metadata.lensModel {
                exifEntries.append(text(42036, value))
            }
        }
        let subEntries: [Entry] = [
            longs(254, [0]),
            longs(256, [UInt32(width)]),
            longs(257, [UInt32(height)]),
            shorts(258, [16, 16, 16]),
            shorts(259, [7]),
            shorts(262, [34892]),
            shorts(274, [1]),
            shorts(277, [3]),
            shorts(284, [1]),
            longs(322, [UInt32(tile)]),
            longs(323, [UInt32(tile)]),
            shorts(339, [1, 1, 1]),
        ]

        let initialHeader = makeHeader(root: rootEntries, sub: subEntries, thumbnail: thumbnail,
                                       tileOffsets: tileOffsets, tileByteCounts: tileByteCounts,
                                       exif: exifEntries)

        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            throw PanoramaFailure("无法创建临时线性 DNG 文件")
        }
        defer {
            if fm.fileExists(atPath: tempURL.path) { try? fm.removeItem(at: tempURL) }
        }

        let handle = try FileHandle(forWritingTo: tempURL)
        do {
            try cancellation.check()
            try handle.write(contentsOf: initialHeader)

            var pixels = [UInt16](repeating: 0, count: tile * tile * 4)
            var rgb = [UInt16](repeating: 0, count: tile * tile * 3)
            for ty in 0..<ny {
                try cancellation.check()
                progress("正在写入线性 DNG 瓦片行 \(ty + 1)/\(ny)")
                for tx in 0..<nx {
                    try cancellation.check()
                    // TIFF and bitmap rows are top-first; bounds use Core Image's lower-left origin.
                    let rect = CGRect(x: CGFloat(tx * tile),
                                      y: CGFloat(height - (ty + 1) * tile),
                                      width: CGFloat(tile), height: CGFloat(tile))
                    pixels.withUnsafeMutableBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        context.render(scaled, toBitmap: base, rowBytes: tile * 8,
                                       bounds: rect, format: .RGBA16,
                                       colorSpace: PanoramaEngine.linearSpace)
                    }
                    rgb.withUnsafeMutableBufferPointer { dst in
                        for i in 0..<(tile * tile) {
                            let src = i * 4
                            let target = i * 3
                            dst[target] = pixels[src]
                            dst[target + 1] = pixels[src + 1]
                            dst[target + 2] = pixels[src + 2]
                        }
                    }
                    let tables = RawLosslessJPEG.buildTables([rgb], width: tile * 3, height: tile,
                                                             components: 3)
                    let blob = rgb.withUnsafeBufferPointer { ptr in
                        RawLosslessJPEG.encode(ptr, width: tile * 3, height: tile,
                                               components: 3, tables: tables)
                    }
                    let position = try handle.offset()
                    guard position + UInt64(blob.count) < UInt64(UInt32.max) else {
                        throw PanoramaFailure("线性 DNG 文件超过 4 GB 限制")
                    }
                    let index = ty * nx + tx
                    tileOffsets[index] = UInt32(position)
                    tileByteCounts[index] = UInt32(blob.count)
                    try handle.write(contentsOf: Data(blob))
                    let remainder = blob.count % 4
                    if remainder != 0 {
                        try handle.write(contentsOf: Data(count: 4 - remainder))
                    }
                }
            }

            try cancellation.check()
            let finalHeader = makeHeader(root: rootEntries, sub: subEntries, thumbnail: thumbnail,
                                         tileOffsets: tileOffsets, tileByteCounts: tileByteCounts,
                                         exif: exifEntries)
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: finalHeader)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: url)
        }
    }

    // MARK: - TIFF header

    private struct Entry {
        var tag: UInt16
        var type: UInt16
        var count: UInt32
        var data: Data
    }

    private static func align4(_ value: Int) -> Int { (value + 3) & ~3 }

    private static func le16(_ value: UInt16) -> Data {
        var v = value.littleEndian
        return Data(bytes: &v, count: 2)
    }

    private static func le32(_ value: UInt32) -> Data {
        var v = value.littleEndian
        return Data(bytes: &v, count: 4)
    }

    private static func rationalBytes(_ value: Double, signed: Bool) -> Data {
        let scaled = (value * 1_000_000).rounded()
        if signed {
            let clamped = max(Double(Int32.min), min(Double(Int32.max), scaled))
            return le32(UInt32(bitPattern: Int32(clamped))) + le32(1_000_000)
        } else {
            let clamped = max(0.0, min(Double(UInt32.max), scaled))
            return le32(UInt32(clamped)) + le32(1_000_000)
        }
    }

    private static func makeHeader(root: [Entry], sub: [Entry], thumbnail: Data,
                                   tileOffsets: [UInt32], tileByteCounts: [UInt32],
                                   exif: [Entry] = []) -> Data {
        var rootEntries = root
        var subEntries = sub
        var exifEntries = exif
        let hasExif = !exifEntries.isEmpty

        func replace(_ entries: inout [Entry], tag: UInt16, type: UInt16,
                     count: Int, data: Data) {
            entries.removeAll { $0.tag == tag }
            entries.append(Entry(tag: tag, type: type, count: UInt32(count), data: data))
        }
        var offsetData = Data()
        var countData = Data()
        for value in tileOffsets { offsetData += le32(value) }
        for value in tileByteCounts { countData += le32(value) }
        replace(&subEntries, tag: 324, type: 4, count: tileOffsets.count, data: offsetData)
        replace(&subEntries, tag: 325, type: 4, count: tileByteCounts.count, data: countData)
        if hasExif {
            rootEntries.removeAll { $0.tag == 34665 }
            rootEntries.append(Entry(tag: 34665, type: 4, count: 1, data: le32(0)))
        }

        rootEntries.sort { $0.tag < $1.tag }
        subEntries.sort { $0.tag < $1.tag }
        exifEntries.sort { $0.tag < $1.tag }

        let rootIFDSize = 2 + rootEntries.count * 12 + 4
        let subOffset = align4(8 + rootIFDSize)
        let subIFDSize = 2 + subEntries.count * 12 + 4
        let exifOffset = align4(subOffset + subIFDSize)
        let exifIFDSize = hasExif ? 2 + exifEntries.count * 12 + 4 : 0
        let payloadStart = align4(exifOffset + exifIFDSize)

        var cursor = payloadStart
        var rootPayloadOffsets: [UInt16: Int] = [:]
        var subPayloadOffsets: [UInt16: Int] = [:]
        var exifPayloadOffsets: [UInt16: Int] = [:]
        for entry in rootEntries where entry.data.count > 4 {
            rootPayloadOffsets[entry.tag] = cursor
            cursor = align4(cursor + entry.data.count)
        }
        for entry in subEntries where entry.data.count > 4 {
            subPayloadOffsets[entry.tag] = cursor
            cursor = align4(cursor + entry.data.count)
        }
        for entry in exifEntries where entry.data.count > 4 {
            exifPayloadOffsets[entry.tag] = cursor
            cursor = align4(cursor + entry.data.count)
        }
        let thumbOffset = align4(cursor)
        let headerEnd = align4(thumbOffset + thumbnail.count)

        func patchInlineLong(_ entries: inout [Entry], tag: UInt16, value: UInt32) {
            guard let index = entries.firstIndex(where: { $0.tag == tag }) else { return }
            entries[index].type = 4
            entries[index].count = 1
            entries[index].data = le32(value)
        }
        patchInlineLong(&rootEntries, tag: 273, value: UInt32(thumbOffset))
        patchInlineLong(&rootEntries, tag: 330, value: UInt32(subOffset))
        if hasExif {
            patchInlineLong(&rootEntries, tag: 34665, value: UInt32(exifOffset))
        }

        var out = Data()
        out.append(contentsOf: [0x49, 0x49, 0x2A, 0x00])
        out += le32(8)

        func appendIFD(_ entries: [Entry], offsets: [UInt16: Int], at offset: Int) {
            while out.count < offset { out.append(0) }
            out += le16(UInt16(entries.count))
            for entry in entries {
                out += le16(entry.tag)
                out += le16(entry.type)
                out += le32(entry.count)
                if entry.data.count <= 4 {
                    out += entry.data
                    out += Data(count: 4 - entry.data.count)
                } else {
                    out += le32(UInt32(offsets[entry.tag] ?? 0))
                }
            }
            out += le32(0)
        }

        appendIFD(rootEntries, offsets: rootPayloadOffsets, at: 8)
        appendIFD(subEntries, offsets: subPayloadOffsets, at: subOffset)
        if hasExif {
            appendIFD(exifEntries, offsets: exifPayloadOffsets, at: exifOffset)
        }

        while out.count < payloadStart { out.append(0) }
        for entry in rootEntries where entry.data.count > 4 {
            out += entry.data
            while out.count % 4 != 0 { out.append(0) }
        }
        for entry in subEntries where entry.data.count > 4 {
            out += entry.data
            while out.count % 4 != 0 { out.append(0) }
        }
        for entry in exifEntries where entry.data.count > 4 {
            out += entry.data
            while out.count % 4 != 0 { out.append(0) }
        }
        while out.count < thumbOffset { out.append(0) }
        out += thumbnail
        while out.count < headerEnd { out.append(0) }
        return out
    }
}
