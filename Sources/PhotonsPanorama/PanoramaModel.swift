import PhotonsCore
import PhotonsLocalization
import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import PhotonsExtensions

public struct PanoramaFailure: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

/// A token shared by the window and its serial worker. Closing the window cancels that job.
public final class PanoramaCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let externalCancellation: () -> Bool
    public init(isCancelled: @escaping () -> Bool = { false }) { externalCancellation = isCancelled }
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public func check() throws {
        lock.lock(); let value = cancelled; lock.unlock()
        if value || externalCancellation() { throw CancellationError() }
    }
}

public struct SensorSize: Codable, Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var source: String
    public init(width: Double, height: Double, source: String) {
        self.width = width; self.height = height; self.source = source
    }
    static func cameraModel(properties: [String: Any]) -> String? {
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let model = tiff?[kCGImagePropertyTIFFModel as String] as? String
        let dng = properties[kCGImagePropertyDNGDictionary as String] as? [String: Any]
        let unique = dng?[kCGImagePropertyDNGUniqueCameraModel as String] as? String
        if let unique, DigitalBack.identify(model ?? "") == nil, DigitalBack.identify(unique) != nil {
            return unique
        }
        return model ?? unique
    }

    public static func identify(properties: [String: Any]) -> SensorSize? {
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let model = (cameraModel(properties: properties) ?? "").uppercased()
        if let back = DigitalBack.identify(model) {
            return SensorSize(width: back.width, height: back.height, source: back.title)
        }
        // Hasselblad's CFV 100C data sheet: 43.8 × 32.9 mm. The actual 3FR model string also
        // contains '/Electronic Shutter'; match the back, not the attached camera or lens.
        if model.contains("CFV 100C") || model.contains("X2D 100C") {
            return SensorSize(width: 43.8, height: 32.9, source: L10n.tr("803071841b91" , String(describing: (model))))
        }
        // Focal-plane resolutions describe physical pitch, unlike print DPI. Reject implausible
        // units and dimensions; missing tags are not evidence of a 36 × 24 mm sensor.
        let unit = (exif[kCGImagePropertyExifFocalPlaneResolutionUnit as String] as? NSNumber)?.intValue
        let mm: Double? = unit == 2 ? 25.4 : (unit == 3 ? 10 : (unit == 4 ? 1 : (unit == 5 ? 0.001 : nil)))
        if let mm, let xr = (exif[kCGImagePropertyExifFocalPlaneXResolution as String] as? NSNumber)?.doubleValue,
           let yr = (exif[kCGImagePropertyExifFocalPlaneYResolution as String] as? NSNumber)?.doubleValue,
           let w = (exif[kCGImagePropertyExifPixelXDimension as String] as? NSNumber)?.doubleValue,
           let h = (exif[kCGImagePropertyExifPixelYDimension as String] as? NSNumber)?.doubleValue, xr > 0, yr > 0 {
            let sw = w / xr * mm, sh = h / yr * mm
            if (10...70).contains(sw), (10...60).contains(sh) {
                return SensorSize(width: sw, height: sh, source: L10n.tr("6470bc680f74"))
            }
        }
        return nil
    }
}

public struct PanoramaSource: Codable {
    public let url: URL
    public let size: CGSize
    public private(set) var sensor: SensorSize?
    public let camera: String
    public let orientation: Int
    public let temperature: Float?
    public let tint: Float?
    public let isRAW:Bool
    let isRenderedRGBTIFF: Bool
    public private(set) var nativeSensorLongEdge: Int?
    public private(set) var panoramaTag: Bool?
    public var suggestsNativePanorama: Bool {
        if panoramaTag == true { return true }
        guard let edge=nativeSensorLongEdge else {return false}
        return max(size.width,size.height) > Double(edge)*1.02
    }
    private let fileSize: Int?
    private let modified: Date?
    public init(url: URL, sensorOverride: SensorSize? = nil) throws {
        let identity = try url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey])
        fileSize = identity.fileSize; modified = identity.contentModificationDate
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else {
            throw PanoramaFailure(L10n.tr("dbf58361c2d4" , String(describing: (url.lastPathComponent))))
        }
        self.url = url
        let type = CGImageSourceGetType(src).flatMap { UTType($0 as String) }
        let imageIOOrientation = (props[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
        let geometry = IIQGeometry.read(url)
        isRAW = IIQGeometry.accepts(url) || type?.conforms(to: .rawImage) == true
        orientation = geometry?.orientation(imageIO: imageIOOrientation).rawValue ?? imageIOOrientation ?? 1
        isRenderedRGBTIFF = !isRAW && type == .tiff && props[kCGImagePropertyColorModel as String] as? String == kCGImagePropertyColorModelRGB as String
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        camera = SensorSize.cameraModel(properties: props) ?? L10n.tr("1e3818fd0c54")
        let model = camera.uppercased()
        if model.contains("CFV 100C") || model.contains("X2D 100C") { nativeSensorLongEdge = 11664 }
        if let back = DigitalBack.identify(camera), [.iq4_150, .iq4_150Achromatic].contains(back.id) {
            nativeSensorLongEdge = 14204
        }
        let software=(tiff[kCGImagePropertyTIFFSoftware as String] as? String ?? "").lowercased()
        let stem=url.deletingPathExtension().lastPathComponent.lowercased()
        let exif=props[kCGImagePropertyExifDictionary as String] as? [String:Any]
        panoramaTag=software.contains("panorama") || software.contains("ptgui") || stem.contains("pano") || stem.contains("全景")
            || PhotonsPanoramaLabel.includesLabel(exif?[kCGImagePropertyExifUserComment as String] as? String)
            || PhotonsPanoramaLabel.isMarked(CGImageSourceCopyMetadataAtIndex(src,0,nil))
        var identified = SensorSize.identify(properties: props)
        // Reading a plate's identity or adding it to the list must not start a full unpack.
        var iiqSize: CGSize?
        if let geometry {
            let upright = geometry.orientation(imageIO: imageIOOrientation).uprightSize(width: geometry.width, height: geometry.height)
            iiqSize = CGSize(width: upright.width, height: upright.height)
        }
        #if os(macOS)
        if geometry == nil, IIQBayer.accepts(url) {
            if let w = exif?[kCGImagePropertyExifPixelXDimension as String] as? NSNumber,
               let h = exif?[kCGImagePropertyExifPixelYDimension as String] as? NSNumber,
               w.doubleValue > 0, h.doubleValue > 0 {
                iiqSize = orientation >= 5 ? CGSize(width: h.doubleValue, height: w.doubleValue)
                                          : CGSize(width: w.doubleValue, height: h.doubleValue)
            }
        }
        #endif
        if let iiqSize {
            size = iiqSize; temperature = nil; tint = nil
        } else if isRAW, let initial = try RAWDecoder.developmentFilter(for: url) {
            let f = try LinearDNGCompatibility.filter(for: url, initial: initial)
            f.isLensCorrectionEnabled = false
            guard let image = f.outputImage else { throw PanoramaFailure(L10n.tr("ae0e8fc37498" , String(describing: (url.lastPathComponent)))) }
            size = image.extent.size
            temperature = f.neutralTemperature; tint = f.neutralTint
        } else if let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
            size = image.extent.size; temperature = nil; tint = nil
        } else { throw PanoramaFailure(L10n.tr("30fe5a21c7fe" , String(describing: (url.lastPathComponent)))) }
        if orientation >= 5, let s = identified {
            identified = SensorSize(width: s.height, height: s.width, source: s.source)
        }
        sensor = sensorOverride ?? identified
    }
    /// Resolve the as-shot balance only when developing a scene. Plate lists stay metadata-only.
    func developmentWhiteBalance() throws -> (Float, Float)? {
        if let temperature, let tint { return (temperature, tint) }
        if IIQGeometry.accepts(url), let filter = try RAWDecoder.developmentFilter(for: url) {
            return (filter.neutralTemperature, filter.neutralTint)
        }
        return nil
    }

    var supportsCameraMosaic: Bool {
        #if os(macOS)
        if IIQBayer.accepts(url) { return true }
        #endif
        return ["3fr", "dng"].contains(url.pathExtension.lowercased())
    }

    /// Gray plates never enter the image library's conversion cache, even if also imported.
    func withPlateSource<T>(_ body: (PanoramaSource) throws -> T) throws -> T {
        #if os(macOS)
        if IIQBayer.accepts(url) {
            try checkUnchanged()
            let result = try IIQBayer.withTemporaryPlate(url) { working in
                let pixels = try PanoramaSource(url: working, sensorOverride: sensor)
                guard pixels.size == size else { throw PanoramaFailure(L10n.tr("8883220d2555")) }
                guard pixels.orientation == orientation else { throw PanoramaFailure(L10n.tr("d9bd50d31ae9")) }
                return try body(pixels)
            }
            try checkUnchanged()
            return result
        }
        #endif
        return try body(self)
    }

    func withSensor(_ value: SensorSize?) -> Self {
        var copy = self
        copy.sensor = value
        return copy
    }
    public func checkUnchanged() throws {
        var fresh = url; fresh.removeAllCachedResourceValues()
        let identity = try fresh.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey])
        guard identity.fileSize == fileSize, identity.contentModificationDate == modified else {
            throw PanoramaFailure(L10n.tr("7e0e69f9c09a" , String(describing: (url.lastPathComponent))))
        }
    }
}

public enum PanoramaRegistrationMode: String, Codable, Sendable {
    case shift, perspective
    public static let perspectiveLCCNotice = "Apply LCC to individual photographs before perspective stitching. A rotated-camera layout does not describe physical lens-shift positions."
}

public struct PanoramaOptions: Codable, Equatable {
    public var avoidMotion = false
    public var matchExposure = true
    public var seamSoftness = 6.0
    /// -1: automatic. Otherwise prefer this source through ambiguous overlap regions.
    public var preferredSource = -1
    public init() {}
}

/// One measured frame fixes the optical origin. Replacing this value replaces the sole
/// constraint; there is no collection of potentially contradictory camera readings.
public struct PanoramaPositionReference:Equatable {
    public let sourceIndex:Int
    /// Same image-circle axes as LCC capture positions: right/up positive.
    public let positionMM:CGPoint
    public init(sourceIndex:Int,positionMM:CGPoint) {self.sourceIndex=sourceIndex;self.positionMM=positionMM}
    public func position(of index:Int,in plan:PanoramaPlan,sensor:SensorSize)->CGPoint {
        let a = plan.relativeShiftCenter(sourceIndex,sensor:sensor), b = plan.relativeShiftCenter(index,sensor:sensor)
        return CGPoint(x:positionMM.x+b.x-a.x,y:positionMM.y+b.y-a.y)
    }
    public func profileOffset(in plan:PanoramaPlan,sensor:SensorSize)->CGPoint {
        let center = plan.relativeShiftCenter(sourceIndex,sensor:sensor)
        return CGPoint(x:center.x-positionMM.x,y:center.y-positionMM.y)
    }
}

public struct OpticalEstimate {
    /// In panorama pixels, upper-left origin. Nil means the fit is underdetermined.
    public var center: CGPoint?
    public var confidence: Double
    public var explanation: String
    public var occludedEdges: [String]
}

/// Whether the rendered plan still describes the geometry and blend settings in the editor.
public enum PanoramaPreviewStatus: Equatable, Sendable {
    case needsAlignment, needsSeamUpdate, current
}

/// The same full-resolution geometry and low-resolution ownership field are consumed by BOTH
/// renderers. Export cannot call registration. Stored coordinates use an upper-left origin;
/// only the Core Image compositor converts them to lower-left coordinates.
public struct PanoramaPlan {
    var placementPieces: [[Int]] = []
    public internal(set) var manuallyPlaced = false
    public internal(set) var lowConfidenceSeams: [PanoramaNarrowSeam] = []
    public var tone = PanoramaToneSettings()
    public var registrationMode: PanoramaRegistrationMode = .shift
    public var isRegistered = true
    public var warps: [PanoramaTransform]? = nil
    public let sources: [PanoramaSource]
    public internal(set) var origins: [CGPoint]
    public internal(set) var size: CGSize
    public let registrationScores: [Double]
    public let whiteBalance: (Float, Float)?
    public var gains: [Double]
    public internal(set) var coverage: PanoramaCoverage? = nil
    /// Frozen only on an export copy. Source origins and seam masks stay on the full canvas.
    public internal(set) var coverageCrop: CGRect?
    public var ownership: [Int16]
    public var blendMasks: [Data] = []
    /// Smooth residual overlap photometry, in full-resolution source coordinates.
    public var photometricGains: [CIImage] = []
    public var maskWidth: Int
    public var maskHeight: Int
    public var optical: OpticalEstimate
    public var options: PanoramaOptions
    public var previewScale: Double
    public var previewImages: [CIImage]
    public var preview: CGImage?
    var coveredPreview: CGImage?
    /// Per-source orientation selection. This is calibration selection, not an implicit correction.
    public var lensProfileSelections: [LCCProfileBinding?] = []
    public var lccState: PanoramaLCCState?
    public var originalPreviewImages: [CIImage]?
    public var lccLinearPreviewImages: [CIImage]?
    public var lccRawPreviews:[CameraMosaic?]?
    public var lccFlatPreviews:[CameraMosaic?]?

    public func previewStatus(for requestedOptions: PanoramaOptions, mode: PanoramaRegistrationMode,
                              alignmentChanged: Bool) -> PanoramaPreviewStatus {
        guard isRegistered, registrationMode == mode, !alignmentChanged else { return .needsAlignment }
        return options == requestedOptions ? .current : .needsSeamUpdate
    }

    public var outputRect: CGRect { coverageCrop ?? lccState?.cropRect ?? CGRect(origin: .zero, size: size) }
    public var outputSize: CGSize { outputRect.size }

    public func applyingCoverageCrop(_ enabled: Bool) -> Self {
        var copy = self
        copy.coverageCrop = enabled ? coverage?.nativeCrop ?? coverageCrop : nil
        return copy
    }

    public func outputSize(cropUncovered: Bool) -> CGSize {
        applyingCoverageCrop(cropUncovered).outputSize
    }

    public func previewImage(cropUncovered: Bool) -> CGImage? {
        cropUncovered ? coveredPreview ?? preview : preview
    }

    public var megapixels: Double { size.width * size.height / 1_000_000 }
    public func sourcePoint(_ index:Int, panorama point:CGPoint) -> CGPoint {
        if let inverse=warps?[index].inverse {return inverse.point(point)}
        return CGPoint(x:point.x-origins[index].x,y:point.y-origins[index].y)
    }
    public func sensorRect(_ index:Int) -> CGRect {CGRect(origin:origins[index],size:sources[index].size)}
    public func sourceRect(_ index: Int, scale: Double = 1) -> CGRect {
        let rect = warps?[index].bounds(sources[index].size) ?? CGRect(origin: origins[index], size: sources[index].size)
        return rect.applying(CGAffineTransform(scaleX: scale, y: scale))
    }
}

/// Small CPU raster for matching/photometry; final pixels stay half-float, scene-linear on the GPU.
struct PanoramaRaster {
    let width: Int
    let height: Int
    let rgba: [Float]
    init(image: CIImage, context: CIContext, width: Int, height: Int) {
        self.width = width; self.height = height
        let scaled = image.transformed(by: CGAffineTransform(scaleX: Double(width) / image.extent.width,
                                                             y: Double(height) / image.extent.height))
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(scaled, toBitmap: &pixels, rowBytes: width * 16,
                       bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf,
                       colorSpace: PanoramaEngine.linearSpace)
        rgba = pixels
    }
    func rgb(_ x: Double, _ y: Double) -> SIMD3<Double>? {
        guard x >= 0, y >= 0, x < Double(width), y < Double(height) else { return nil }
        let cx = min(x, Double(width-1)), cy = min(y, Double(height-1))
        let ix = min(width-2, Int(cx)), iy = min(height-2, Int(cy)), fx = cx - Double(ix), fy = cy - Double(iy)
        func value(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let p = (y * width + x) * 4
            return SIMD3(Double(rgba[p]), Double(rgba[p + 1]), Double(rgba[p + 2]))
        }
        return (value(ix, iy) * (1-fx) + value(ix+1, iy) * fx) * (1-fy)
            + (value(ix, iy+1) * (1-fx) + value(ix+1, iy+1) * fx) * fy
    }
    var gray: GrayRaster {
        GrayRaster(width: width, height: height, values: stride(from: 0, to: rgba.count, by: 4).map {
            sqrt(max(0, Double(rgba[$0]) * 0.2126 + Double(rgba[$0+1]) * 0.7152 + Double(rgba[$0+2]) * 0.0722))
        })
    }
}

struct GrayRaster {
    let width: Int
    let height: Int
    let values: [Double]
    func sample(_ x: Double, _ y: Double) -> Double {
        let ix = min(width-2, max(0, Int(x))), iy = min(height-2, max(0, Int(y)))
        let fx = min(1, max(0, x-Double(ix))), fy = min(1, max(0, y-Double(iy)))
        let p = iy * width + ix
        return (values[p] * (1-fx) + values[p+1] * fx) * (1-fy)
            + (values[p+width] * (1-fx) + values[p+width+1] * fx) * fy
    }
}

func median(_ input: [Double]) -> Double {
    guard !input.isEmpty else { return 0 }
    let sorted = input.sorted(); return sorted[sorted.count / 2]
}

func leastSquares(_ rows: [[Double]], _ values: [Double]) -> [Double]? {
    guard let first = rows.first, !first.isEmpty, rows.count >= first.count, rows.count == values.count else { return nil }
    let n = first.count
    var matrix = [[Double]](repeating:[Double](repeating:0,count:n+1),count:n)
    for (row,value) in zip(rows,values) { for a in 0..<n {
        for b in 0..<n { matrix[a][b] += row[a]*row[b] }
        matrix[a][n] += row[a]*value
    }}
    for k in 0..<n {
        let pivot = (k..<n).max { abs(matrix[$0][k]) < abs(matrix[$1][k]) }!
        matrix.swapAt(k,pivot)
        guard abs(matrix[k][k])>1e-8 else { return nil }
        let d = matrix[k][k]; for j in k...n { matrix[k][j] /= d }
        for i in 0..<n where i != k { let f = matrix[i][k]; for j in k...n { matrix[i][j] -= f*matrix[k][j] } }
    }
    return matrix.map { $0[n] }
}
