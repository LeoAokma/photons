// PhotonsHDRMerge — MIT HDR merge engine in scene-linear RGB.
//
// Public API (fixed by task 795; 796 decodes frames into these types and writes the result).
// No Core / Catalog / ImageCodecs dependency, no file I/O, no GPL code.

/// One input frame: scene-linear RGB Float32, row-major, top-down, 3 floats per pixel.
public struct HDRMergeFrame: Sendable {
    public var width: Int
    public var height: Int
    /// Row-major, top-down, 3 Float32 per pixel (R,G,B), scene-linear. count == width*height*3.
    public var rgb: [Float]
    /// EXIF 曝光三要素（可缺省；只用于亮度排序与曝光比兜底，不做颜色/解码处理）。
    public var exposureTime: Double?
    public var iso: Double?
    public var fNumber: Double?

    public init(width: Int, height: Int, rgb: [Float],
                exposureTime: Double? = nil, iso: Double? = nil, fNumber: Double? = nil) {
        self.width = width
        self.height = height
        self.rgb = rgb
        self.exposureTime = exposureTime
        self.iso = iso
        self.fNumber = fNumber
    }
}

public enum HDRMergeDeghost: String, Sendable, Equatable, CaseIterable {
    case none, low, medium, high
}

public struct HDRMergeEngineOptions: Sendable, Equatable {
    public var align: Bool = true
    public var deghost: HDRMergeDeghost = .none
    /// 特征工作分辨率长边上限（LightCraft WORK_EDGE = 1200）。
    public var maxFeatureEdge: Int = 1200
    /// 去鬼影一致性测试的降采样长边上限（LightCraft DEGHOST_EDGE = 2048）。
    public var deghostEdge: Int = 2048
    /// 特征 RANSAC 的确定性种子（每次调用同一 seed 结果一致）。
    public var seed: UInt64 = 1

    public init(align: Bool = true,
                deghost: HDRMergeDeghost = .none,
                maxFeatureEdge: Int = 1200,
                deghostEdge: Int = 2048,
                seed: UInt64 = 1) {
        self.align = align
        self.deghost = deghost
        self.maxFeatureEdge = maxFeatureEdge
        self.deghostEdge = deghostEdge
        self.seed = seed
    }
}

public struct HDRMergeAlignment: Sendable, Equatable {
    /// "identity" / "translation" / "similarity" / "homography"
    public var model: String
    /// 3×3 row-major, 把「参考帧全分辨率像素坐标 (x,y,1)」映射到「该帧全分辨率坐标」；
    /// 参考帧自己 = identity。行主序第 3 行 = (g,h,1)。
    public var matrix: [Double]
    public var inliers: Int
    public var rmsPixels: Double
    public var matchCount: Int

    public init(model: String, matrix: [Double], inliers: Int, rmsPixels: Double, matchCount: Int) {
        self.model = model
        self.matrix = matrix
        self.inliers = inliers
        self.rmsPixels = rmsPixels
        self.matchCount = matchCount
    }

    public static let identityMatrix: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]

    public static func identity(matchCount: Int = 0) -> HDRMergeAlignment {
        HDRMergeAlignment(model: "identity", matrix: identityMatrix, inliers: 0,
                          rmsPixels: 0, matchCount: matchCount)
    }
}

public struct HDRMergeResult: Sendable {
    public var width: Int
    public var height: Int
    /// 参考帧几何、参考帧单位下的场景线性 radiance；count == width*height*3。
    public var radiance: [Float]
    /// 输入数组下标（不是亮度序位）。
    public var referenceIndex: Int
    /// 输入顺序；相对参考帧的曝光（EV，log2 k；参考帧 = 0；更暗的帧 = 负数）。
    public var exposureEV: [Double]
    /// 全部帧都有 EXIF 三要素时给出的 EXIF 基准 EV（同参考帧），否则 nil。
    public var exposureEVExif: [Double]?
    /// 输入顺序；参考帧 = identity。
    public var alignments: [HDRMergeAlignment]
    /// 输入顺序；本引擎估的白位（解码空间 clip）。同一相机包围所有帧共用一个值（见 §2.2-4）。
    public var clipLevels: [Float]
    /// deghost == .none 时 nil；否则是全分辨率、每像素 0..1 的 union 蒙版（1 = 判为鬼影）。
    public var ghostMask: [Float]?
    public var report: [String]

    public init(width: Int, height: Int, radiance: [Float], referenceIndex: Int,
                exposureEV: [Double], exposureEVExif: [Double]?,
                alignments: [HDRMergeAlignment], clipLevels: [Float],
                ghostMask: [Float]?, report: [String]) {
        self.width = width
        self.height = height
        self.radiance = radiance
        self.referenceIndex = referenceIndex
        self.exposureEV = exposureEV
        self.exposureEVExif = exposureEVExif
        self.alignments = alignments
        self.clipLevels = clipLevels
        self.ghostMask = ghostMask
        self.report = report
    }
}

public enum HDRMergeError: Error, Sendable, Equatable, CustomStringConvertible {
    case notEnoughFrames(Int)
    case mismatchedSize(String)
    case invalidPixels(String)
    case tooManyPixels(String)

    public var description: String {
        switch self {
        case .notEnoughFrames(let n):
            return "HDR merge needs at least 2 frames (got \(n))"
        case .mismatchedSize(let why):
            return "HDR merge needs frames of the same size: \(why)"
        case .invalidPixels(let why):
            return "HDR frame pixels are invalid: \(why)"
        case .tooManyPixels(let why):
            return "HDR frame is too large or empty: \(why)"
        }
    }
}
