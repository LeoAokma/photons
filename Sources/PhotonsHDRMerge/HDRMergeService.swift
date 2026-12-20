import Foundation
import PhotonsLocalization

/// MIT native HDR merge service. Same public shape / Failure vocabulary as the retired GPL
/// `PhotonsExtensions.HDRMergeService`, but the work is done in-process by `HDRMergePipeline`
/// (no child process, no tool discovery).
public final class HDRMergeService: @unchecked Sendable {

    public struct Outcome: Sendable {
        public let output: URL
        public let width: Int
        public let height: Int
        public let bytes: Int
        public let frameCount: Int
        public let whiteLevel: Int
        public let metadataFrom: URL
        public let reference: URL
        public let exposureEV: [Double]
        public let report: [String]

        public init(output: URL, width: Int, height: Int, bytes: Int, frameCount: Int,
                    whiteLevel: Int, metadataFrom: URL, reference: URL,
                    exposureEV: [Double], report: [String]) {
            self.output = output
            self.width = width
            self.height = height
            self.bytes = bytes
            self.frameCount = frameCount
            self.whiteLevel = whiteLevel
            self.metadataFrom = metadataFrom
            self.reference = reference
            self.exposureEV = exposureEV
            self.report = report
        }
    }

    public enum Failure: Error, CustomStringConvertible, Sendable {
        case toolMissing
        case notEnoughFrames(Int)
        case linearDNG(String)
        case notCFARaw(String)
        case unsupportedFormat(String)
        case incompatibleFrames(String)
        case unreadable(String)
        case cannotWrite(String)
        case toolFailed(String)

        public var code: String {
            switch self {
            case .toolMissing: return "tool_missing"
            case .notEnoughFrames: return "not_enough_frames"
            case .linearDNG: return "linear_dng"
            case .notCFARaw: return "not_a_cfa_dng"
            case .unsupportedFormat: return "unsupported_compression"
            case .incompatibleFrames: return "geometry_mismatch"
            case .unreadable: return "io_error"
            case .cannotWrite: return "write_failed"
            case .toolFailed: return "internal"
            }
        }

        public var description: String {
            switch self {
            case .toolMissing:
                return Loc.t("未找到 hdrmerge-swift（应随 app 提供于 Contents/Resources/bin/）")
            case .notEnoughFrames(let n):
                return Loc.t("至少需要两张 DNG 才能合并（当前 {0} 张）", String(describing: (n)))
            case .linearDNG:
                return Loc.t("选中的是已去马赛克的线性 DNG（Lightroom / ProRAW 产物），没有 Bayer 数据可合并")
            case .notCFARaw:
                return Loc.t("选中的文件不是 CFA RAW")
            case .unsupportedFormat:
                return Loc.t("这个 DNG 的压缩方式尚不支持（Deflate / JPEG XL）")
            case .incompatibleFrames:
                return Loc.t("这些照片无法合并：尺寸、CFA 相位或拍摄格式不一致")
            case .unreadable(let path):
                return Loc.t("无法读取 {0}（可能已移动或没有权限）", String(describing: (path)))
            case .cannotWrite(let path):
                return Loc.t("无法写入 {0}（检查目录权限）", String(describing: (path)))
            case .toolFailed(let message):
                return Loc.t("合并工具异常退出：{0}", String(describing: (message)))
            }
        }

        public static func wrap(_ error: Error) -> Failure {
            if let failure = error as? Failure { return failure }
            if let pipeline = error as? HDRMergePipelineError {
                switch pipeline {
                case .notEnoughFrames(let n): return .notEnoughFrames(n)
                case .unreadable(let message): return .unreadable(message)
                case .incompatible(let message): return .incompatibleFrames(message)
                case .cannotWrite(let message): return .cannotWrite(message)
                case .failed(let message): return .toolFailed(message)
                }
            }
            if let engine = error as? HDRMergeError {
                switch engine {
                case .notEnoughFrames(let n): return .notEnoughFrames(n)
                case .mismatchedSize(let message): return .incompatibleFrames(message)
                case .invalidPixels(let message), .tooManyPixels(let message):
                    return .toolFailed(message)
                }
            }
            return .toolFailed(error.localizedDescription)
        }
    }

    public typealias ProgressHandler = @Sendable (String) -> Void

    public var mergeOverride: (@Sendable ([URL], URL?, HDRMergeDeghost, ProgressHandler?, ((URL) -> Void)?) throws -> Outcome)?

    public init() {}

    public var isAvailable: Bool { true }

    public static let mergeableExtensions: Set<String> = ["dng"]

    public static func uniqueURL(base metadataFrom: URL, in directory: URL) -> URL {
        let stem = metadataFrom.deletingPathExtension().lastPathComponent
        var candidate = directory.appendingPathComponent("\(stem)-merged.dng")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(stem)-merged-\(n).dng")
            n += 1
        }
        return candidate
    }

    @discardableResult
    public func merge(_ frames: [URL], outputDirectory: URL? = nil,
                      deghost: HDRMergeDeghost = .none,
                      align: Bool = true,
                      progress: ProgressHandler? = nil,
                      onOutput: ((URL) -> Void)? = nil) throws -> Outcome {
        guard frames.count >= 2 else { throw Failure.notEnoughFrames(frames.count) }
        if let override = mergeOverride {
            let outcome = try override(frames, outputDirectory, deghost, progress, nil)
            onOutput?(outcome.output)
            return outcome
        }
        var options = HDRMergeEngineOptions()
        options.align = align
        options.deghost = deghost
        do {
            let result = try HDRMergePipeline.merge(frames,
                                                    outputDirectory: outputDirectory,
                                                    options: options,
                                                    progress: progress,
                                                    isCancelled: nil)
            let outcome = Outcome(output: result.output,
                                  width: result.width,
                                  height: result.height,
                                  bytes: result.bytes,
                                  frameCount: result.frameCount,
                                  whiteLevel: result.whiteLevel,
                                  metadataFrom: result.metadataFrom,
                                  reference: result.reference,
                                  exposureEV: result.exposureEV,
                                  report: result.report)
            onOutput?(outcome.output)
            return outcome
        } catch {
            throw Failure.wrap(error)
        }
    }

    @discardableResult
    public func mergeSelection(_ frames: [URL], outputDirectory: URL? = nil,
                               deghost: HDRMergeDeghost = .none,
                               align: Bool = true,
                               progress: ProgressHandler? = nil,
                               onOutput: ((URL) -> Void)? = nil) throws -> Outcome {
        let raws = frames.filter { Self.mergeableExtensions.contains($0.pathExtension.lowercased()) }
        return try merge(raws.sorted { Self.captureKey($0) < Self.captureKey($1) },
                         outputDirectory: outputDirectory,
                         deghost: deghost,
                         align: align,
                         progress: progress,
                         onOutput: onOutput)
    }

    public func compatibilityIssue(_ frames: [URL]) throws -> String? {
        do {
            return try HDRMergePipeline.compatibilityIssue(frames)
        } catch {
            throw Failure.wrap(error)
        }
    }

    static func captureKey(_ url: URL) -> String {
        url.lastPathComponent
    }
}
