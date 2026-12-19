import Foundation

// 782 — 可序列化旋转全景 manifest。weights 为每帧 UInt8 量化 mask（0…255，重构 = byte / 255）。
public struct RotationPanoramaManifest: Codable, Equatable, Sendable {
    public var schema: String = "photons.panorama.rotation"
    public var version: Int = 1
    public var projection: String
    public var canvas: Canvas
    public var frames: [Frame]
    public var maskWidth: Int
    public var maskHeight: Int
    public var weights: [Data]
    public var exposureGains: [Double]
    public var crop: Crop? = nil

    public struct Crop: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    public struct Canvas: Codable, Equatable, Sendable {
        public var width: Int
        public var height: Int
        public var focalPixels: Double
        public var originX: Double
        public var originY: Double
        public var hfovDegrees: Double
        public var vfovDegrees: Double
        public var outputScale: Double

        public init(width: Int, height: Int, focalPixels: Double, originX: Double, originY: Double,
                    hfovDegrees: Double, vfovDegrees: Double, outputScale: Double) {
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

    public struct Frame: Codable, Equatable, Sendable {
        public var filename: String
        public var width: Int
        public var height: Int
        public var hfovDegrees: Double
        public var focalPixels: Double
        public var rotation: [Double]
        public var yawDegrees: Double
        public var pitchDegrees: Double
        public var rollDegrees: Double

        public init(filename: String, width: Int, height: Int, hfovDegrees: Double,
                    focalPixels: Double, rotation: [Double],
                    yawDegrees: Double, pitchDegrees: Double, rollDegrees: Double) {
            self.filename = filename
            self.width = width
            self.height = height
            self.hfovDegrees = hfovDegrees
            self.focalPixels = focalPixels
            self.rotation = rotation
            self.yawDegrees = yawDegrees
            self.pitchDegrees = pitchDegrees
            self.rollDegrees = rollDegrees
        }
    }

    public init(plan: RotationPanoramaPlan) {
        self.schema = "photons.panorama.rotation"
        self.version = 1
        self.projection = plan.canvas.projection.rawValue
        self.canvas = Canvas(width: plan.canvas.width, height: plan.canvas.height,
                             focalPixels: plan.canvas.focalPixels,
                             originX: plan.canvas.originX, originY: plan.canvas.originY,
                             hfovDegrees: plan.canvas.hfovDegrees,
                             vfovDegrees: plan.canvas.vfovDegrees,
                             outputScale: plan.canvas.outputScale)
        var manifestFrames: [Frame] = []
        var manifestWeights: [Data] = []
        let maskCount = plan.maskWidth * plan.maskHeight
        for i in 0..<plan.sources.count {
            let source = plan.sources[i]
            let pose = plan.poses[i]
            manifestFrames.append(Frame(filename: source.url.lastPathComponent,
                                        width: source.width, height: source.height,
                                        hfovDegrees: pose.hfovDegrees,
                                        focalPixels: pose.focalPixels,
                                        rotation: pose.rotation,
                                        yawDegrees: pose.yawDegrees,
                                        pitchDegrees: pose.pitchDegrees,
                                        rollDegrees: pose.rollDegrees))
            var quantized = [UInt8](repeating: 0, count: maskCount)
            if i < plan.blendMasks.count {
                let data = plan.blendMasks[i]
                var floats = [Float](repeating: 0, count: maskCount)
                if data.count == maskCount * 4 {
                    _ = floats.withUnsafeMutableBytes { raw in
                        data.copyBytes(to: raw)
                    }
                }
                for p in 0..<maskCount {
                    let w = Double(floats[p])
                    let scaled = (w * 255.0).rounded()
                    let clamped = min(255.0, max(0.0, scaled))
                    quantized[p] = UInt8(clamped.isFinite ? clamped : 0)
                }
            }
            manifestWeights.append(Data(quantized))
        }
        self.frames = manifestFrames
        self.maskWidth = plan.maskWidth
        self.maskHeight = plan.maskHeight
        self.weights = manifestWeights
        self.exposureGains = plan.exposureGains
        self.crop = nil
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decoded(from data: Data) throws -> RotationPanoramaManifest {
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(RotationPanoramaManifest.self, from: data)
        } catch {
            throw PanoramaFailure("无法解析旋转全景 manifest")
        }
    }

    public func validate() throws {
        guard schema == "photons.panorama.rotation" else {
            throw PanoramaFailure("manifest schema 不匹配：\(schema)")
        }
        guard version == 1 else {
            throw PanoramaFailure("不支持的 manifest 版本：\(version)")
        }
        guard RotationPanoramaProjection(rawValue: projection) != nil else {
            throw PanoramaFailure("未知的投影类型：\(projection)")
        }
        guard canvas.width > 0, canvas.height > 0 else {
            throw PanoramaFailure("画布尺寸无效")
        }
        let canvasNumbers = [canvas.focalPixels, canvas.originX, canvas.originY,
                             canvas.hfovDegrees, canvas.vfovDegrees, canvas.outputScale]
        guard canvasNumbers.allSatisfy({ $0.isFinite }),
              canvas.focalPixels > 0, canvas.outputScale > 0 else {
            throw PanoramaFailure("画布数值无效")
        }
        guard maskWidth > 0, maskHeight > 0 else {
            throw PanoramaFailure("mask 尺寸无效")
        }
        guard frames.count == weights.count,
              frames.count == exposureGains.count,
              !frames.isEmpty else {
            throw PanoramaFailure("manifest 帧/权重/曝光增益数量不一致")
        }
        let expected = maskWidth * maskHeight
        for data in weights {
            guard data.count == expected else {
                throw PanoramaFailure("权重长度与 mask 尺寸不一致")
            }
        }
        for g in exposureGains {
            guard g.isFinite, g > 0 else {
                throw PanoramaFailure("曝光增益无效")
            }
        }
        for frame in frames {
            guard frame.width > 0, frame.height > 0 else {
                throw PanoramaFailure("帧尺寸无效：\(frame.filename)")
            }
            let numbers = [frame.hfovDegrees, frame.focalPixels,
                           frame.yawDegrees, frame.pitchDegrees, frame.rollDegrees]
            guard numbers.allSatisfy({ $0.isFinite }),
                  frame.focalPixels > 0, frame.hfovDegrees > 0 else {
                throw PanoramaFailure("帧参数无效：\(frame.filename)")
            }
            guard frame.rotation.count == 9,
                  RotationPanoramaGeometry.isOrthonormal(frame.rotation, tolerance: 1e-5) else {
                throw PanoramaFailure("帧旋转矩阵非正交：\(frame.filename)")
            }
        }
        if let crop = crop {
            let numbers = [crop.x, crop.y, crop.width, crop.height]
            guard numbers.allSatisfy({ $0.isFinite }),
                  crop.width > 0, crop.height > 0,
                  crop.x >= -1e-9, crop.y >= -1e-9,
                  crop.x + crop.width <= 1.0 + 1e-6,
                  crop.y + crop.height <= 1.0 + 1e-6 else {
                throw PanoramaFailure("裁切区域无效")
            }
        }
    }
}
