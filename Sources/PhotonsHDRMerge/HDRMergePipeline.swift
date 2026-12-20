import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import PhotonsCore
import PhotonsPanorama
import PhotonsLocalization

// MARK: - Manifest

public struct HDRMergeManifestAlignment: Codable, Sendable, Equatable {
    public var model: String
    public var inliers: Int
    public var rmsPixels: Double
    public var matchCount: Int
    public var matrix: [Double]

    public init(model: String, inliers: Int, rmsPixels: Double, matchCount: Int, matrix: [Double]) {
        self.model = model
        self.inliers = inliers
        self.rmsPixels = rmsPixels
        self.matchCount = matchCount
        self.matrix = matrix
    }
}

public struct HDRMergeManifest: Codable, Sendable, Equatable {
    public var schema: Int
    public var sources: [String]
    public var referenceIndex: Int
    public var metadataFrom: String
    public var exposureEV: [Double]
    public var deghost: String
    public var align: Bool
    public var clip: Double
    public var alignments: [HDRMergeManifestAlignment]
    public var engineVersion: String

    public init(schema: Int, sources: [String], referenceIndex: Int, metadataFrom: String,
                exposureEV: [Double], deghost: String, align: Bool, clip: Double,
                alignments: [HDRMergeManifestAlignment], engineVersion: String) {
        self.schema = schema
        self.sources = sources
        self.referenceIndex = referenceIndex
        self.metadataFrom = metadataFrom
        self.exposureEV = exposureEV
        self.deghost = deghost
        self.align = align
        self.clip = clip
        self.alignments = alignments
        self.engineVersion = engineVersion
    }
}

// MARK: - Result / errors

public struct HDRMergePipelineResult: Sendable {
    public let output: URL
    public let width: Int
    public let height: Int
    public let bytes: Int
    public let frameCount: Int
    public let reference: URL
    public let metadataFrom: URL
    public let whiteLevel: Int
    public let exposureEV: [Double]
    public let clipLevel: Float
    public let report: [String]

    public init(output: URL, width: Int, height: Int, bytes: Int, frameCount: Int,
                reference: URL, metadataFrom: URL, whiteLevel: Int,
                exposureEV: [Double], clipLevel: Float, report: [String]) {
        self.output = output
        self.width = width
        self.height = height
        self.bytes = bytes
        self.frameCount = frameCount
        self.reference = reference
        self.metadataFrom = metadataFrom
        self.whiteLevel = whiteLevel
        self.exposureEV = exposureEV
        self.clipLevel = clipLevel
        self.report = report
    }
}

public enum HDRMergePipelineError: Error, Sendable, Equatable, CustomStringConvertible {
    case notEnoughFrames(Int)
    case unreadable(String)
    case incompatible(String)
    case cannotWrite(String)
    case failed(String)

    public var code: String {
        switch self {
        case .notEnoughFrames: return "not_enough_frames"
        case .unreadable: return "io_error"
        case .incompatible: return "geometry_mismatch"
        case .cannotWrite: return "write_failed"
        case .failed: return "internal"
        }
    }

    public var description: String {
        switch self {
        case .notEnoughFrames(let n):
            return Loc.t("至少需要两张 DNG 才能合并（当前 {0} 张）", String(describing: n))
        case .unreadable(let path):
            return Loc.t("无法读取 {0}（可能已移动或没有权限）", path)
        case .incompatible(let message):
            return message.isEmpty
                ? Loc.t("这些照片无法合并：尺寸、CFA 相位或拍摄格式不一致")
                : message
        case .cannotWrite(let path):
            return Loc.t("无法写入 {0}（检查目录权限）", path)
        case .failed(let message):
            return message
        }
    }
}

// MARK: - Pipeline

public enum HDRMergePipeline {

    private static let manifestNamespace = "https://photons.app/ns/hdrmerge/1.0/"
    private static let manifestPrefix = "photonsHDR"
    private static let manifestPath = "photonsHDR:Manifest"
    private static let softwareName = "Photons HDR Merge"

    /// 解码 → 引擎 → 线性 DNG + EXIF + XMP manifest。阻塞，调用方负责放后台线程。
    public static func merge(_ frames: [URL], outputDirectory: URL? = nil,
                             options: HDRMergeEngineOptions = HDRMergeEngineOptions(),
                             progress: (@Sendable (String) -> Void)? = nil,
                             isCancelled: (@Sendable () -> Bool)? = nil) throws -> HDRMergePipelineResult {
        // 1. validation
        guard frames.count >= 2 else {
            throw HDRMergePipelineError.notEnoughFrames(frames.count)
        }
        guard frames.count <= 32 else {
            throw HDRMergePipelineError.failed("too many frames")
        }
        let fm = FileManager.default
        for url in frames {
            guard fm.fileExists(atPath: url.path),
                  url.pathExtension.lowercased() == "dng" else {
                throw HDRMergePipelineError.unreadable(url.path)
            }
        }
        try checkCancelled(isCancelled)

        // 2. decode each frame into scene-linear RGB Float32
        let decoder: RAWDecoder
        do {
            decoder = try RAWDecoder()
        } catch {
            throw HDRMergePipelineError.failed("\(error)")
        }
        let n = frames.count
        var engineFrames: [HDRMergeFrame] = []
        engineFrames.reserveCapacity(n)
        var referenceSize: (width: Int, height: Int)?
        var report: [String] = []

        for (i, url) in frames.enumerated() {
            try checkCancelled(isCancelled)
            let decodedImage: LinearImage
            do {
                decodedImage = try decoder.decode(url)
            } catch {
                throw HDRMergePipelineError.unreadable(url.path)
            }
            let img = decodedImage.orientation == .up ? decodedImage : decodedImage.oriented()
            try checkCancelled(isCancelled)

            let w = img.width
            let h = img.height
            if let expected = referenceSize {
                guard w == expected.width, h == expected.height else {
                    throw HDRMergePipelineError.incompatible(
                        Loc.t("尺寸不一致：{0}×{1} 与 {2}×{3}",
                              String(describing: expected.width),
                              String(describing: expected.height),
                              String(describing: w),
                              String(describing: h)))
                }
            } else {
                referenceSize = (w, h)
            }

            let pixelTotal = w * h
            var rgb = [Float](repeating: 0, count: pixelTotal * 3)
            var clampedPixels = 0
            img.rgba.withUnsafeBufferPointer { src in
                for p in 0..<pixelTotal {
                    let o = p * 4
                    let r = Float(src[o])
                    let g = Float(src[o + 1])
                    let b = Float(src[o + 2])
                    if (r.isFinite && r < 0) || (g.isFinite && g < 0) || (b.isFinite && b < 0) {
                        clampedPixels += 1
                    }
                    let t = p * 3
                    rgb[t] = (r.isFinite && r < 0) ? 0 : r
                    rgb[t + 1] = (g.isFinite && g < 0) ? 0 : g
                    rgb[t + 2] = (b.isFinite && b < 0) ? 0 : b
                }
            }
            let exif = readEXIF(from: url)
            engineFrames.append(HDRMergeFrame(width: w, height: h, rgb: rgb,
                                              exposureTime: exif.exposureTime,
                                              iso: exif.iso.map(Double.init),
                                              fNumber: exif.fNumber))
            let ratio = pixelTotal > 0 ? Double(clampedPixels) / Double(pixelTotal) : 0
            report.append(String(format: "decode %d: %dx%d clampedPixels=%.4f (%d/%d)",
                                 i, w, h, ratio, clampedPixels, pixelTotal))
            progress?(Loc.t("解码 {0}/{1}…",
                            String(describing: i + 1),
                            String(describing: n)))
            try checkCancelled(isCancelled)
        }

        // 3. align + merge
        progress?(Loc.t("对齐并合并…"))
        let engineOptions = options
        let result = try HDRMergeEngine().merge(engineFrames,
                                                options: engineOptions,
                                                progress: nil,
                                                isCancelled: isCancelled)
        try checkCancelled(isCancelled)

        // 4. metadata source = darkest frame (smallest EV, ties by input index)
        let evs = result.exposureEV
        var metadataFromIndex = 0
        for i in 1..<evs.count where evs[i] < evs[metadataFromIndex] {
            metadataFromIndex = i
        }
        guard result.referenceIndex >= 0, result.referenceIndex < frames.count else {
            throw HDRMergePipelineError.failed("engine returned an invalid reference index")
        }

        // 5. output path
        let directory = outputDirectory ?? frames[0].deletingLastPathComponent()
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw HDRMergePipelineError.cannotWrite(directory.path)
        }
        let final = HDRMergeService.uniqueURL(base: frames[metadataFromIndex], in: directory)

        let metadata = writerMetadata(from: frames[metadataFromIndex])
        let manifest = HDRMergeManifest(
            schema: 1,
            sources: frames.map { $0.lastPathComponent },
            referenceIndex: result.referenceIndex,
            metadataFrom: frames[metadataFromIndex].lastPathComponent,
            exposureEV: evs,
            deghost: options.deghost.rawValue,
            align: options.align,
            clip: Double(result.clipLevels.first ?? 0),
            alignments: result.alignments.map {
                HDRMergeManifestAlignment(model: $0.model,
                                          inliers: $0.inliers,
                                          rmsPixels: $0.rmsPixels,
                                          matchCount: $0.matchCount,
                                          matrix: $0.matrix)
            },
            engineVersion: "PhotonsHDRMerge/1")
        let manifestData: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            manifestData = try encoder.encode(manifest)
        } catch {
            throw HDRMergePipelineError.failed("manifest encode failed: \(error)")
        }

        // 6. write linear DNG
        progress?(Loc.t("写入 DNG…"))
        try checkCancelled(isCancelled)
        let width = result.width
        let height = result.height
        let pixelTotal = width * height
        var rgba = [Float](repeating: 1, count: pixelTotal * 4)
        result.radiance.withUnsafeBufferPointer { src in
            for p in 0..<pixelTotal {
                let s = p * 3
                let d = p * 4
                rgba[d] = src[s]
                rgba[d + 1] = src[s + 1]
                rgba[d + 2] = src[s + 2]
                rgba[d + 3] = 1
            }
        }
        let bitmap = rgba.withUnsafeBytes { Data($0) }
        let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let image = CIImage(bitmapData: bitmap,
                            bytesPerRow: width * 16,
                            size: CGSize(width: width, height: height),
                            format: .RGBAf,
                            colorSpace: linearSpace)
        let context = CIContext(options: [.workingColorSpace: linearSpace,
                                          .cacheIntermediates: false])
        let cancellation = PanoramaCancellation(isCancelled: isCancelled ?? { false })
        let field = LinearDNGManifestField(namespace: manifestNamespace,
                                           prefix: manifestPrefix,
                                           path: manifestPath)
        do {
            try LinearDNGWriter.write(image: image, context: context, to: final,
                                      manifest: manifestData,
                                      cancellation: cancellation,
                                      progress: { _ in },
                                      manifestField: field,
                                      metadata: metadata)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw HDRMergePipelineError.cannotWrite(final.path)
        }

        let bytes = ((try? fm.attributesOfItem(atPath: final.path)[.size]) as? NSNumber)?.intValue ?? 0
        let whiteLevel = readWhiteLevel(from: final) ?? 65535
        report.append(contentsOf: result.report)
        return HDRMergePipelineResult(
            output: final,
            width: width,
            height: height,
            bytes: bytes,
            frameCount: n,
            reference: frames[result.referenceIndex],
            metadataFrom: frames[metadataFromIndex],
            whiteLevel: whiteLevel,
            exposureEV: evs,
            clipLevel: result.clipLevels.first ?? 0,
            report: report)
    }

    /// 读回 XMP `photonsHDR:Manifest` → JSON；无/解包失败/解码失败返回 nil（不抛）。
    public static func manifest(from url: URL) -> HDRMergeManifest? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let raw = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let meta = CGImageMetadataCreateMutableCopy(raw) else {
            return nil
        }
        _ = CGImageMetadataRegisterNamespaceForPrefix(
            meta, manifestNamespace as CFString, manifestPrefix as CFString, nil)
        guard let value = CGImageMetadataCopyStringValueWithPath(
            meta, nil, manifestPath as CFString) as String?,
              let data = PanoramaMetadataPacket.data(value) else {
            return nil
        }
        return try? JSONDecoder().decode(HDRMergeManifest.self, from: data)
    }

    /// 轻量预检（不解码像素）：读文件存在、扩展名、CGImageSource 尺寸；给出中文原因或 nil。
    public static func compatibilityIssue(_ frames: [URL]) throws -> String? {
        if frames.isEmpty { return Loc.t("没有可合并的帧") }
        let fm = FileManager.default
        var first: (width: Int, height: Int)?
        for url in frames {
            guard fm.fileExists(atPath: url.path),
                  url.pathExtension.lowercased() == "dng" else {
                return Loc.t("无法读取 {0}（可能已移动或没有权限）", url.path)
            }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                  let w = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,
                  let h = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue,
                  w > 0, h > 0 else {
                return Loc.t("无法读取 {0}（可能已移动或没有权限）", url.path)
            }
            if let expected = first {
                if w != expected.width || h != expected.height {
                    return Loc.t("尺寸不一致：{0}×{1} 与 {2}×{3}",
                                 String(describing: expected.width),
                                 String(describing: expected.height),
                                 String(describing: w),
                                 String(describing: h))
                }
            } else {
                first = (w, h)
            }
        }
        return nil
    }

    // MARK: - helpers

    private static func checkCancelled(_ isCancelled: (@Sendable () -> Bool)?) throws {
        if isCancelled?() == true { throw CancellationError() }
    }

    private struct FrameEXIF {
        var exposureTime: Double?
        var iso: Int?
        var fNumber: Double?
        var make: String?
        var model: String?
        var lensModel: String?
        var dateTimeOriginal: String?
        var offsetTimeOriginal: String?
        var subSecTimeOriginal: String?
    }

    private static func readEXIF(from url: URL) -> FrameEXIF {
        var out = FrameEXIF()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return out
        }
        let tiff = (props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        let exif = (props[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        out.exposureTime = doubleValue(exif[kCGImagePropertyExifExposureTime as String])
        out.fNumber = doubleValue(exif[kCGImagePropertyExifFNumber as String])
        out.iso = intValue(exif[kCGImagePropertyExifISOSpeedRatings as String])
        out.make = tiff[kCGImagePropertyTIFFMake as String] as? String
        out.model = tiff[kCGImagePropertyTIFFModel as String] as? String
        out.lensModel = exif[kCGImagePropertyExifLensModel as String] as? String
            ?? readEXIFASCII(from: url, tag: 42036)
        out.dateTimeOriginal = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String
            ?? readEXIFASCII(from: url, tag: 36867)
        // ImageIO drops OffsetTimeOriginal (and sometimes SubsecTimeOriginal) from DNG properties
        // dictionaries; fall back to the raw Exif IFD tags so the timestamp triple is inherited.
        out.offsetTimeOriginal = exif[kCGImagePropertyExifOffsetTimeOriginal as String] as? String
            ?? readEXIFASCII(from: url, tag: 36881)
        out.subSecTimeOriginal = exif[kCGImagePropertyExifSubsecTimeOriginal as String] as? String
            ?? readEXIFASCII(from: url, tag: 37521)
        return out
    }

    /// Minimal raw TIFF reader for an ASCII EXIF tag (used when ImageIO omits the property).
    private static func readEXIFASCII(from url: URL, tag: UInt16) -> String? {
        guard let data = try? Data(contentsOf: url), data.count >= 8 else { return nil }
        func u16(_ o: Int) -> UInt16? {
            guard o >= 0, o + 2 <= data.count else { return nil }
            return UInt16(data[o]) | (UInt16(data[o + 1]) << 8)
        }
        func u32(_ o: Int) -> UInt32? {
            guard o >= 0, o + 4 <= data.count else { return nil }
            return UInt32(data[o]) | (UInt32(data[o + 1]) << 8)
                | (UInt32(data[o + 2]) << 16) | (UInt32(data[o + 3]) << 24)
        }
        guard data[0] == 0x49, data[1] == 0x49, u16(2) == 0x2A, let root = u32(4) else { return nil }
        func ifd(_ offset: Int) -> [UInt16: (type: UInt16, count: Int, field: Data)]? {
            guard let n = u16(offset), offset + 2 + Int(n) * 12 + 4 <= data.count else { return nil }
            var tags: [UInt16: (UInt16, Int, Data)] = [:]
            for i in 0..<Int(n) {
                let base = offset + 2 + i * 12
                guard let t = u16(base), let type = u16(base + 2), let count = u32(base + 4) else { return nil }
                tags[t] = (type, Int(count), data.subdata(in: base + 8..<base + 12))
            }
            return tags
        }
        guard let rootTags = ifd(Int(root)), let exifEntry = rootTags[34665] else { return nil }
        let exifOffset = Int(exifEntry.field[0]) | (Int(exifEntry.field[1]) << 8)
            | (Int(exifEntry.field[2]) << 16) | (Int(exifEntry.field[3]) << 24)
        guard let exifTags = ifd(exifOffset), let entry = exifTags[tag] else { return nil }
        let raw: Data
        if entry.count <= 4 {
            raw = entry.field.prefix(entry.count)
        } else {
            let offset = Int(entry.field[0]) | (Int(entry.field[1]) << 8)
                | (Int(entry.field[2]) << 16) | (Int(entry.field[3]) << 24)
            guard offset >= 0, offset + entry.count <= data.count else { return nil }
            raw = data.subdata(in: offset..<(offset + entry.count))
        }
        var bytes = [UInt8](raw)
        while let last = bytes.last, last == 0 { bytes.removeLast() }
        guard !bytes.isEmpty else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func writerMetadata(from url: URL) -> LinearDNGWriterMetadata {
        let exif = readEXIF(from: url)
        var meta = LinearDNGWriterMetadata()
        meta.software = softwareName
        meta.uniqueCameraModel = softwareName
        meta.make = exif.make
        meta.model = exif.model
        meta.dateTime = exif.dateTimeOriginal
        meta.dateTimeOriginal = exif.dateTimeOriginal
        meta.offsetTimeOriginal = exif.offsetTimeOriginal
        meta.subSecTimeOriginal = exif.subSecTimeOriginal
        meta.exposureTime = exif.exposureTime
        meta.fNumber = exif.fNumber
        meta.iso = exif.iso
        meta.lensModel = exif.lensModel
        meta.userComment = softwareName
        return meta
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let list = value as? [NSNumber], let first = list.first { return first.intValue }
        if let list = value as? [Any] {
            if let number = list.first as? NSNumber { return number.intValue }
        }
        if let string = value as? String { return Int(string) }
        return nil
    }

    // MARK: - minimal TIFF reader for tag 50717 (WhiteLevel)

    private static func readWhiteLevel(from url: URL) -> Int? {
        guard let data = try? Data(contentsOf: url), data.count >= 8 else { return nil }
        func u16(_ offset: Int) -> UInt16? {
            guard offset >= 0, offset + 2 <= data.count else { return nil }
            return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            return UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
        }
        guard data[0] == 0x49, data[1] == 0x49, u16(2) == 0x2A, let root = u32(4) else { return nil }

        func parseIFD(_ offset: Int) -> (tags: [UInt16: (type: UInt16, count: UInt32, valueOffset: UInt32)], next: UInt32)? {
            guard let count = u16(offset), offset + 2 + Int(count) * 12 + 4 <= data.count else { return nil }
            var tags: [UInt16: (UInt16, UInt32, UInt32)] = [:]
            for i in 0..<Int(count) {
                let base = offset + 2 + i * 12
                guard let tag = u16(base), let type = u16(base + 2),
                      let n = u32(base + 4), let value = u32(base + 8) else { return nil }
                tags[tag] = (type, n, value)
            }
            return (tags, u32(offset + 2 + Int(count) * 12) ?? 0)
        }
        func longValue(_ entry: (type: UInt16, count: UInt32, valueOffset: UInt32)) -> Int? {
            if entry.count == 1 { return Int(entry.valueOffset) }
            guard entry.type == 4, entry.count >= 1 else { return nil }
            return u32(Int(entry.valueOffset)).map(Int.init)
        }

        let rootIFD = parseIFD(Int(root))
        var subWhite: Int?
        if let rootIFD, let subEntry = rootIFD.tags[330] {
            let subOffsets: [Int]
            if subEntry.count == 1 {
                subOffsets = [Int(subEntry.valueOffset)]
            } else {
                subOffsets = (0..<Int(subEntry.count)).compactMap { i in
                    subEntry.valueOffset + UInt32(i * 4)
                }.compactMap { u32(Int($0)).map(Int.init) }
            }
            for subOffset in subOffsets {
                if let sub = parseIFD(subOffset), let white = sub.tags[50717] {
                    subWhite = longValue(white)
                }
            }
        }
        if let subWhite { return subWhite }
        if let rootWhite = rootIFD?.tags[50717] { return longValue(rootWhite) }
        return nil
    }
}
