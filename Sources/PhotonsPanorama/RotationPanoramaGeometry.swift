import Foundation
import CoreGraphics
import CoreImage
import ImageIO

// 782 — 旋转全景几何。
//
// 坐标与数学约定（全模块一致）：
// - 连续图像坐标：原点左上，x 右、y 下；像素 (i,j) 中心是 (i+0.5, j+0.5)；主点为图像几何中心。
// - 相机坐标：x 右、y 下、z 前（光轴）。透视连续点 p=(x,y) 的射线：
//   d = normalize(((x-W/2)/f, (y-H/2)/f, 1))，f = (W/2)/tan(hfov/2)。
//   所有几何函数都接收连续坐标，调用方负责 +0.5。
// - 世界坐标 = 第 0 帧的相机坐标；R_i 把帧 i 的相机射线映到世界：d_world = R_i · d_i。
// - Euler：R = Ry(yaw) · Rx(pitch) · Rz(roll)（行主序），反解在 |pitch| < 89.9° 时唯一。
// - 公式形式参考 Hugin/libpano13 的数学（独立重写，未复制 GPL 代码）。

public enum RotationPanoramaProjection: String, Codable, CaseIterable, Sendable {
    case perspective, cylindrical, spherical
}

public struct RotationPanoramaSource: Codable, Equatable, Sendable {
    public let url: URL
    public let width: Int
    public let height: Int
    public let isRAW: Bool
    /// 显示坐标系下的水平视场角（已按 EXIF 方向旋转后的宽度计算）。
    public let initialHFOVDegrees: Double
    /// 像素焦距。像素焦距是旋转不变量：orientation 5–8 交换宽高后保持不变，
    /// 只由原始（未旋转）像素尺寸 + 35mm 等效焦距（或 fallback 显示宽度）确定。
    public let focalPixels: Double
    public let focalFromEXIF: Bool

    private var fileSize: Int64?
    private var fileMTime: Double?

    public init(url: URL, width: Int, height: Int, isRAW: Bool,
                initialHFOVDegrees: Double, focalFromEXIF: Bool,
                focalPixels: Double? = nil) {
        self.url = url
        self.width = width
        self.height = height
        self.isRAW = isRAW
        self.initialHFOVDegrees = initialHFOVDegrees
        self.focalPixels = focalPixels
            ?? RotationPanoramaGeometry.focalPixels(width: width, hfovDegrees: initialHFOVDegrees)
        self.focalFromEXIF = focalFromEXIF
        self.fileSize = nil
        self.fileMTime = nil
    }

    enum CodingKeys: String, CodingKey {
        case url, width, height, isRAW, initialHFOVDegrees, focalPixels, focalFromEXIF
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.url = try c.decode(URL.self, forKey: .url)
        self.width = try c.decode(Int.self, forKey: .width)
        self.height = try c.decode(Int.self, forKey: .height)
        self.isRAW = try c.decode(Bool.self, forKey: .isRAW)
        self.initialHFOVDegrees = try c.decode(Double.self, forKey: .initialHFOVDegrees)
        let decodedFocal = try c.decodeIfPresent(Double.self, forKey: .focalPixels)
        self.focalPixels = decodedFocal
            ?? RotationPanoramaGeometry.focalPixels(width: width, hfovDegrees: initialHFOVDegrees)
        self.focalFromEXIF = try c.decode(Bool.self, forKey: .focalFromEXIF)
        self.fileSize = nil
        self.fileMTime = nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(isRAW, forKey: .isRAW)
        try c.encode(initialHFOVDegrees, forKey: .initialHFOVDegrees)
        try c.encode(focalPixels, forKey: .focalPixels)
        try c.encode(focalFromEXIF, forKey: .focalFromEXIF)
    }

    public static func == (lhs: RotationPanoramaSource, rhs: RotationPanoramaSource) -> Bool {
        lhs.url == rhs.url && lhs.width == rhs.width && lhs.height == rhs.height
            && lhs.isRAW == rhs.isRAW && lhs.initialHFOVDegrees == rhs.initialHFOVDegrees
            && lhs.focalPixels == rhs.focalPixels && lhs.focalFromEXIF == rhs.focalFromEXIF
    }

    private static let rawExtensions: Set<String> = [
        "dng", "cr3", "cr2", "nef", "arw", "raf", "rw2", "orf", "rwl", "pef", "srw", "x3f",
        "iiq", "mos", "mrw", "3fr", "erf", "kdc", "dcr", "srf", "raw"
    ]

    static func isRawURL(_ url: URL) -> Bool {
        rawExtensions.contains(url.pathExtension.lowercased())
    }

    private static func anyValue(_ properties: [AnyHashable: Any], _ key: String) -> Any? {
        if let value = properties[key] { return value }
        if let value = properties[AnyHashable(key)] { return value }
        return nil
    }

    private static func focal35mmFromEXIF(_ exif: [String: Any]) -> Double? {
        let keys = [kCGImagePropertyExifFocalLenIn35mmFilm as String]
        for key in keys {
            if let n = exif[key] as? NSNumber {
                let v = n.doubleValue
                if v.isFinite, v > 0 { return v }
            }
        }
        return nil
    }

    public static func read(url: URL, focal35mmOverride: Double? = nil,
                            assumedHFOVDegrees: Double = 50) throws -> RotationPanoramaSource {
        let name = url.lastPathComponent
        let freshURL = URL(fileURLWithPath: url.path)
        let values: URLResourceValues?
        do {
            values = try freshURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        } catch {
            throw PanoramaFailure("无法读取源图：\(name)")
        }
        guard let size = values?.fileSize else {
            throw PanoramaFailure("无法读取源图：\(name)")
        }
        let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0

        let isRAW = isRawURL(url)
        var width = 0
        var height = 0
        var orientation = 1
        var focal35: Double? = focal35mmOverride

        if isRAW {
            guard let filter = CIRAWFilter(imageURL: freshURL) else {
                throw PanoramaFailure("无法解码 RAW：\(name)")
            }
            let properties = filter.properties
            let pw = (anyValue(properties, kCGImagePropertyPixelWidth as String) as? NSNumber)?.intValue
            let ph = (anyValue(properties, kCGImagePropertyPixelHeight as String) as? NSNumber)?.intValue
            width = pw ?? Int(filter.nativeSize.width)
            height = ph ?? Int(filter.nativeSize.height)
            if focal35 == nil {
                let exif = (anyValue(properties, kCGImagePropertyExifDictionary as String) as? [String: Any])
                    ?? (anyValue(properties, "{Exif}") as? [String: Any]) ?? [:]
                focal35 = focal35mmFromEXIF(exif)
            }
        } else {
            guard let source = CGImageSourceCreateWithURL(freshURL as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
                throw PanoramaFailure("无法读取源图：\(name)")
            }
            width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            if focal35 == nil {
                let exif = (properties[kCGImagePropertyExifDictionary] as? [String: Any]) ?? [:]
                focal35 = focal35mmFromEXIF(exif)
            }
        }

        guard width > 0, height > 0 else {
            throw PanoramaFailure("源图尺寸无效：\(name)")
        }

        // 像素焦距是旋转不变量：先按未旋转像素尺寸与 35mm 等效焦距确定 focalPixels，
        // 再按 EXIF 方向交换显示宽高；显示 HFOV 由旋转后的显示宽度 + 同一 focalPixels 反算。
        let originalWidth = width
        if [5, 6, 7, 8].contains(orientation) {
            swap(&width, &height)
        }

        let initialHFOV: Double
        let focalPixels: Double
        let fromEXIF: Bool
        if let f35 = focal35, f35.isFinite, f35 > 0 {
            let rawHFOV = 2.0 * atan(18.0 / f35) * 180.0 / .pi
            let landscapeHFOV = min(150.0, max(10.0, rawHFOV))
            focalPixels = RotationPanoramaGeometry.focalPixels(width: originalWidth,
                                                               hfovDegrees: landscapeHFOV)
            let displayHFOV = RotationPanoramaGeometry.hfovDegrees(width: width,
                                                                    focalPixels: focalPixels)
            initialHFOV = min(150.0, max(10.0, displayHFOV))
            fromEXIF = true
        } else {
            let assumed = assumedHFOVDegrees.isFinite ? assumedHFOVDegrees : 50.0
            initialHFOV = min(150.0, max(10.0, assumed))
            focalPixels = RotationPanoramaGeometry.focalPixels(width: width,
                                                               hfovDegrees: initialHFOV)
            fromEXIF = false
        }

        var result = RotationPanoramaSource(url: url, width: width, height: height,
                                            isRAW: isRAW, initialHFOVDegrees: initialHFOV,
                                            focalFromEXIF: fromEXIF,
                                            focalPixels: focalPixels)
        result.fileSize = Int64(size)
        result.fileMTime = mtime
        return result
    }

    public func checkUnchanged() throws {
        let name = url.lastPathComponent
        let freshURL = URL(fileURLWithPath: url.path)
        guard let values = try? freshURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize else {
            throw PanoramaFailure("源文件不可读：\(name)")
        }
        let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        if let originalSize = fileSize, let originalTime = fileMTime {
            if Int64(size) != originalSize || abs(mtime - originalTime) > 1e-3 {
                throw PanoramaFailure("源文件已变化：\(name)")
            }
        }
    }
}

public struct RotationPose: Codable, Equatable, Sendable {
    public var rotation: [Double]
    public var focalPixels: Double
    public var hfovDegrees: Double

    public init(rotation: [Double], focalPixels: Double, hfovDegrees: Double) {
        self.rotation = rotation
        self.focalPixels = focalPixels
        self.hfovDegrees = hfovDegrees
    }

    public init(yawDegrees: Double, pitchDegrees: Double, rollDegrees: Double,
                width: Int, height: Int, hfovDegrees: Double) {
        let f = RotationPanoramaGeometry.focalPixels(width: width, hfovDegrees: hfovDegrees)
        self.rotation = RotationPanoramaGeometry.rotation(yawDegrees: yawDegrees,
                                                          pitchDegrees: pitchDegrees,
                                                          rollDegrees: rollDegrees)
        self.focalPixels = f
        self.hfovDegrees = hfovDegrees
    }

    public var yawDegrees: Double {
        RotationPanoramaGeometry.euler(fromRotation: rotation)?.yaw ?? 0
    }

    public var pitchDegrees: Double {
        RotationPanoramaGeometry.euler(fromRotation: rotation)?.pitch ?? 0
    }

    public var rollDegrees: Double {
        RotationPanoramaGeometry.euler(fromRotation: rotation)?.roll ?? 0
    }

    public func validate() throws {
        guard rotation.count == 9, rotation.allSatisfy({ $0.isFinite }) else {
            throw PanoramaFailure("姿态旋转矩阵无效")
        }
        guard focalPixels.isFinite, focalPixels > 0 else {
            throw PanoramaFailure("姿态焦距无效")
        }
        guard hfovDegrees.isFinite, hfovDegrees > 0 else {
            throw PanoramaFailure("姿态 HFOV 无效")
        }
        guard RotationPanoramaGeometry.isOrthonormal(rotation, tolerance: 1e-5) else {
            throw PanoramaFailure("姿态旋转矩阵非正交")
        }
        guard RotationPanoramaGeometry.euler(fromRotation: rotation) != nil else {
            throw PanoramaFailure("姿态 pitch 超过 89.9°，无法反解 Euler 角")
        }
    }
}

public struct RotationPanoramaCanvas: Codable, Equatable, Sendable {
    public var projection: RotationPanoramaProjection
    public var width: Int
    public var height: Int
    public var focalPixels: Double
    public var originX: Double
    public var originY: Double
    public var hfovDegrees: Double
    public var vfovDegrees: Double
    public var outputScale: Double

    public init(projection: RotationPanoramaProjection, width: Int, height: Int,
                focalPixels: Double, originX: Double, originY: Double,
                hfovDegrees: Double, vfovDegrees: Double, outputScale: Double) {
        self.projection = projection
        self.width = width
        self.height = height
        self.focalPixels = focalPixels
        self.originX = originX
        self.originY = originY
        self.hfovDegrees = hfovDegrees
        self.vfovDegrees = vfovDegrees
        self.outputScale = outputScale
    }
}

public enum RotationPanoramaGeometry {
    // MARK: - 3×3 matrix helpers (row-major)

    @inline(__always)
    static func mul(_ a: [Double], _ b: [Double]) -> [Double] {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 {
                r[i * 3 + j] = a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j]
            }
        }
        return r
    }

    @inline(__always)
    static func mulVec(_ r: [Double], _ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3<Double>(r[0] * v.x + r[1] * v.y + r[2] * v.z,
                      r[3] * v.x + r[4] * v.y + r[5] * v.z,
                      r[6] * v.x + r[7] * v.y + r[8] * v.z)
    }

    @inline(__always)
    static func mulTransposeVec(_ r: [Double], _ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3<Double>(r[0] * v.x + r[3] * v.y + r[6] * v.z,
                      r[1] * v.x + r[4] * v.y + r[7] * v.z,
                      r[2] * v.x + r[5] * v.y + r[8] * v.z)
    }

    static func transpose(_ r: [Double]) -> [Double] {
        [r[0], r[3], r[6], r[1], r[4], r[7], r[2], r[5], r[8]]
    }

    static func identity() -> [Double] {
        [1, 0, 0, 0, 1, 0, 0, 0, 1]
    }

    static func determinant(_ r: [Double]) -> Double {
        r[0] * (r[4] * r[8] - r[5] * r[7])
            - r[1] * (r[3] * r[8] - r[5] * r[6])
            + r[2] * (r[3] * r[7] - r[4] * r[6])
    }

    static func isOrthonormal(_ r: [Double], tolerance: Double) -> Bool {
        guard r.count == 9, r.allSatisfy({ $0.isFinite }) else { return false }
        // R·Rᵀ ≈ I
        for i in 0..<3 {
            for j in 0..<3 {
                let dot = r[i * 3] * r[j * 3] + r[i * 3 + 1] * r[j * 3 + 1] + r[i * 3 + 2] * r[j * 3 + 2]
                let target = i == j ? 1.0 : 0.0
                if abs(dot - target) > tolerance { return false }
            }
        }
        let det = determinant(r)
        return abs(det - 1.0) <= tolerance
    }

    // MARK: - Euler

    public static func rotation(yawDegrees: Double, pitchDegrees: Double, rollDegrees: Double) -> [Double] {
        let yaw = yawDegrees * .pi / 180.0
        let pitch = pitchDegrees * .pi / 180.0
        let roll = rollDegrees * .pi / 180.0
        let cy = cos(yaw), sy = sin(yaw)
        let cx = cos(pitch), sx = sin(pitch)
        let cz = cos(roll), sz = sin(roll)
        // Ry(yaw)
        let ry: [Double] = [cy, 0, sy, 0, 1, 0, -sy, 0, cy]
        // Rx(pitch)
        let rx: [Double] = [1, 0, 0, 0, cx, -sx, 0, sx, cx]
        // Rz(roll)
        let rz: [Double] = [cz, -sz, 0, sz, cz, 0, 0, 0, 1]
        return mul(mul(ry, rx), rz)
    }

    public static func euler(fromRotation r: [Double]) -> (yaw: Double, pitch: Double, roll: Double)? {
        guard r.count == 9, r.allSatisfy({ $0.isFinite }) else { return nil }
        let sinPitch = -r[5] // R[1][2]
        let clamped = min(1.0, max(-1.0, sinPitch))
        let pitch = asin(clamped)
        let pitchDeg = pitch * 180.0 / .pi
        if abs(pitchDeg) >= 89.9 { return nil }
        let yaw = atan2(r[2], r[8]) * 180.0 / .pi
        let roll = atan2(r[3], r[4]) * 180.0 / .pi
        guard yaw.isFinite, roll.isFinite, pitchDeg.isFinite else { return nil }
        return (yaw, pitchDeg, roll)
    }

    // MARK: - Focal / HFOV

    public static func focalPixels(width: Int, hfovDegrees: Double) -> Double {
        Double(width) / 2.0 / tan(hfovDegrees * .pi / 360.0)
    }

    public static func hfovDegrees(width: Int, focalPixels: Double) -> Double {
        guard focalPixels > 0 else { return 0 }
        return 2.0 * atan(Double(width) / (2.0 * focalPixels)) * 180.0 / .pi
    }

    // MARK: - Rays

    public static func sourceRay(sourcePoint: CGPoint, width: Int, height: Int,
                                 focalPixels: Double) -> SIMD3<Double> {
        let dx = (Double(sourcePoint.x) - Double(width) / 2.0) / focalPixels
        let dy = (Double(sourcePoint.y) - Double(height) / 2.0) / focalPixels
        let v = SIMD3<Double>(dx, dy, 1.0)
        let len = (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
        guard len.isFinite, len > 0 else { return SIMD3<Double>(0, 0, 1) }
        return v / len
    }

    public static func projectRay(_ ray: SIMD3<Double>, canvas: RotationPanoramaCanvas) -> CGPoint? {
        let len = (ray.x * ray.x + ray.y * ray.y + ray.z * ray.z).squareRoot()
        guard len.isFinite, len > 1e-12 else { return nil }
        let d = ray / len
        let f = canvas.focalPixels
        guard f.isFinite, f > 0 else { return nil }
        var u: Double = 0
        var v: Double = 0
        switch canvas.projection {
        case .perspective:
            guard d.z > 0 else { return nil }
            u = f * d.x / d.z
            v = f * d.y / d.z
        case .cylindrical:
            let r = (d.x * d.x + d.z * d.z).squareRoot()
            guard r > 1e-6 else { return nil }
            u = f * atan2(d.x, d.z)
            v = f * d.y / r
        case .spherical:
            let r = (d.x * d.x + d.z * d.z).squareRoot()
            u = f * atan2(d.x, d.z)
            v = f * atan2(d.y, r)
        }
        let cx = u + canvas.originX
        let cy = v + canvas.originY
        guard cx.isFinite, cy.isFinite else { return nil }
        return CGPoint(x: cx, y: cy)
    }

    public static func unprojectCanvasPoint(_ point: CGPoint, canvas: RotationPanoramaCanvas) -> SIMD3<Double>? {
        let f = canvas.focalPixels
        guard f.isFinite, f > 0 else { return nil }
        let u = Double(point.x) - canvas.originX
        let v = Double(point.y) - canvas.originY
        guard u.isFinite, v.isFinite else { return nil }
        var d: SIMD3<Double>
        switch canvas.projection {
        case .perspective:
            d = SIMD3<Double>(u / f, v / f, 1.0)
        case .cylindrical:
            let lambda = u / f
            d = SIMD3<Double>(sin(lambda), v / f, cos(lambda))
        case .spherical:
            let lambda = u / f
            let phi = v / f
            let cp = cos(phi)
            d = SIMD3<Double>(sin(lambda) * cp, sin(phi), cos(lambda) * cp)
        }
        let len = (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
        guard len.isFinite, len > 1e-12 else { return nil }
        return d / len
    }

    public static func canvasPoint(forSourcePoint p: CGPoint, pose: RotationPose,
                                   source: RotationPanoramaSource,
                                   canvas: RotationPanoramaCanvas) -> CGPoint? {
        guard pose.rotation.count == 9, pose.focalPixels.isFinite, pose.focalPixels > 0 else { return nil }
        let cam = sourceRay(sourcePoint: p, width: source.width, height: source.height,
                            focalPixels: pose.focalPixels)
        let world = mulVec(pose.rotation, cam)
        return projectRay(world, canvas: canvas)
    }

    public static func sourcePoint(forCanvasPoint p: CGPoint, pose: RotationPose,
                                   source: RotationPanoramaSource,
                                   canvas: RotationPanoramaCanvas) -> CGPoint? {
        guard pose.rotation.count == 9, pose.focalPixels.isFinite, pose.focalPixels > 0 else { return nil }
        guard let world = unprojectCanvasPoint(p, canvas: canvas) else { return nil }
        let cam = mulTransposeVec(pose.rotation, world)
        guard cam.z > 1e-6 else { return nil }
        let f = pose.focalPixels * 1.0
        let x = f * cam.x / cam.z + Double(source.width) / 2.0
        let y = f * cam.y / cam.z + Double(source.height) / 2.0
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: x, y: y)
    }

    // MARK: - Canvas fit

    public static func fitCanvas(sources: [RotationPanoramaSource], poses: [RotationPose],
                                 projection: RotationPanoramaProjection,
                                 outputScale: Double) throws -> RotationPanoramaCanvas {
        guard outputScale.isFinite, outputScale > 0, outputScale <= 8 else {
            throw PanoramaFailure("outputScale 必须在 (0, 8] 范围内")
        }
        guard sources.count == poses.count, !sources.isEmpty else {
            throw PanoramaFailure("画布拟合要求源与位姿数量一致且非空")
        }
        for pose in poses {
            try pose.validate()
        }
        let n = poses.count
        let focalSum = poses.reduce(0.0) { $0 + $1.focalPixels }
        let fOut = focalSum / Double(n) * outputScale
        guard fOut.isFinite, fOut > 0 else {
            throw PanoramaFailure("画布焦距无效")
        }

        var minU = Double.infinity
        var maxU = -Double.infinity
        var minV = Double.infinity
        var maxV = -Double.infinity

        // 四条边各 33 个等距点（含角）。
        let samples = 32
        for (source, pose) in zip(sources, poses) {
            let w = Double(source.width)
            let h = Double(source.height)
            var points: [CGPoint] = []
            points.reserveCapacity(132)
            for i in 0...samples {
                let t = Double(i) / Double(samples)
                points.append(CGPoint(x: t * w, y: 0))
            }
            for i in 0...samples {
                let t = Double(i) / Double(samples)
                points.append(CGPoint(x: w, y: t * h))
            }
            for i in 0...samples {
                let t = Double(i) / Double(samples)
                points.append(CGPoint(x: (1.0 - t) * w, y: h))
            }
            for i in 0...samples {
                let t = Double(i) / Double(samples)
                points.append(CGPoint(x: 0, y: (1.0 - t) * h))
            }
            let lambdaC = atan2(pose.rotation[2], pose.rotation[8])
            for p in points {
                let cam = sourceRay(sourcePoint: p, width: source.width, height: source.height,
                                    focalPixels: pose.focalPixels)
                var world = mulVec(pose.rotation, cam)
                let wl = (world.x * world.x + world.y * world.y + world.z * world.z).squareRoot()
                guard wl.isFinite, wl > 1e-12 else { throw PanoramaFailure("边界射线无效") }
                world = world / wl
                let u: Double
                let v: Double
                switch projection {
                case .perspective:
                    guard world.z > 0.05 else {
                        throw PanoramaFailure("perspective projection cannot cover 180 degrees or more")
                    }
                    u = fOut * world.x / world.z
                    v = fOut * world.y / world.z
                case .cylindrical:
                    let lambdaRaw = atan2(world.x, world.z)
                    let lambda = lambdaRaw + 2.0 * .pi * ((lambdaC - lambdaRaw) / (2.0 * .pi)).rounded()
                    let r = (world.x * world.x + world.z * world.z).squareRoot()
                    guard r >= 0.05 else {
                        throw PanoramaFailure("cylindrical projection cannot cover the pole")
                    }
                    u = fOut * lambda
                    v = fOut * world.y / r
                case .spherical:
                    let lambdaRaw = atan2(world.x, world.z)
                    let lambda = lambdaRaw + 2.0 * .pi * ((lambdaC - lambdaRaw) / (2.0 * .pi)).rounded()
                    let r = (world.x * world.x + world.z * world.z).squareRoot()
                    u = fOut * lambda
                    v = fOut * atan2(world.y, r)
                }
                guard u.isFinite, v.isFinite else { throw PanoramaFailure("画布投影无效") }
                minU = min(minU, u)
                maxU = max(maxU, u)
                minV = min(minV, v)
                maxV = max(maxV, v)
            }
        }

        guard minU.isFinite, maxU.isFinite, minV.isFinite, maxV.isFinite else {
            throw PanoramaFailure("画布边界无效")
        }

        var originX = 0.0
        var originY = 0.0
        var width = 1
        var height = 1
        var hfov = 0.0
        var vfov = 0.0

        switch projection {
        case .perspective:
            originX = -minU
            originY = -minV
            width = max(1, Int(ceil(maxU - minU)))
            height = max(1, Int(ceil(maxV - minV)))
            hfov = 2.0 * atan(Double(width) / (2.0 * fOut)) * 180.0 / .pi
            vfov = 2.0 * atan(Double(height) / (2.0 * fOut)) * 180.0 / .pi
        case .cylindrical, .spherical:
            let spanU = maxU - minU
            if spanU / fOut >= 350.0 * .pi / 180.0 {
                originX = .pi * fOut
                width = max(1, Int((2.0 * .pi * fOut).rounded()))
                hfov = 360.0 * Double(width) / (2.0 * .pi * fOut)
            } else {
                originX = -minU
                width = max(1, Int(ceil(spanU)))
                hfov = Double(width) / fOut * 180.0 / .pi
            }
            let spanV = maxV - minV
            if projection == .spherical, spanV / fOut >= 175.0 * .pi / 180.0 {
                originY = (.pi / 2.0) * fOut
                height = max(1, Int((.pi * fOut).rounded()))
                vfov = 180.0 * Double(height) / (.pi * fOut)
            } else {
                originY = -minV
                height = max(1, Int(ceil(spanV)))
                vfov = Double(height) / fOut * 180.0 / .pi
            }
        }

        let pixels = Int64(width) * Int64(height)
        guard width > 0, height > 0, pixels > 0, pixels <= 600_000_000 else {
            throw PanoramaFailure("全景画布超过 6 亿像素上限：\(width)×\(height)")
        }
        let outputs = [originX, originY, fOut, hfov, vfov]
        guard outputs.allSatisfy({ $0.isFinite }) else {
            throw PanoramaFailure("画布参数无效")
        }

        return RotationPanoramaCanvas(projection: projection, width: width, height: height,
                                      focalPixels: fOut, originX: originX, originY: originY,
                                      hfovDegrees: hfov, vfovDegrees: vfov, outputScale: outputScale)
    }
}
