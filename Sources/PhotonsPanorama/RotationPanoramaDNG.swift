import Foundation
import CoreImage
import ImageIO

public enum RotationPanoramaDNG {
    /// 编码 manifest → 合成全尺寸 premultiplied 线性 CIImage → 781 LinearDNGWriter。
    /// 不做任何 tone-map / 几何变换 / 裁切；不重算配准。
    public static func write(plan: RotationPanoramaPlan,
                             to url: URL,
                             cancellation: PanoramaCancellation = .init(),
                             progress: PanoramaEngine.Progress = { _ in }) throws {
        try cancellation.check()
        let target = url.standardizedFileURL
        for source in plan.sources {
            if source.url.standardizedFileURL == target {
                throw PanoramaFailure("输出路径不能覆盖输入：\(url.path)")
            }
        }
        let manifest = try RotationPanoramaManifest(plan: plan)
        try manifest.validate()
        let data = try manifest.encoded()
        let image = try RotationPanoramaEngine().composite(plan, cancellation: cancellation)
        let context = CIContext(options: [.workingColorSpace: RotationPanoramaEngine.linearSpace,
                                          .cacheIntermediates: false])
        let parent = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try LinearDNGWriter.write(image: image, context: context, to: url,
                                  manifest: data, cancellation: cancellation, progress: progress,
                                  markPanorama: plan.sources.count > 1)
    }

    /// 从 DNG 内嵌 XMP 读回 manifest。找不到 / 解包失败 / JSON 失败 / validate 失败 → 抛 PanoramaFailure。
    public static func manifest(from url: URL) throws -> RotationPanoramaManifest {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw PanoramaFailure("无法打开线性 DNG：\(url.lastPathComponent)")
        }
        guard let raw = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else {
            throw PanoramaFailure("线性 DNG 缺少 XMP 元数据：\(url.lastPathComponent)")
        }
        let meta: CGMutableImageMetadata
        if let copy = CGImageMetadataCreateMutableCopy(raw) {
            meta = copy
        } else {
            throw PanoramaFailure("无法复制线性 DNG 的 XMP 元数据：\(url.lastPathComponent)")
        }
        _ = CGImageMetadataRegisterNamespaceForPrefix(
            meta,
            PhotonsPanoramaLabel.namespace as CFString,
            PhotonsPanoramaLabel.prefix as CFString,
            nil)
        guard let value = CGImageMetadataCopyStringValueWithPath(
            meta, nil, "photonsPano:Manifest" as CFString) as String? else {
            throw PanoramaFailure("线性 DNG 缺少 photonsPano:Manifest：\(url.lastPathComponent)")
        }
        guard let data = PanoramaMetadataPacket.data(value) else {
            throw PanoramaFailure("无法解包线性 DNG 的全景 manifest")
        }
        let manifest = try RotationPanoramaManifest.decoded(from: data)
        try manifest.validate()
        return manifest
    }
}
