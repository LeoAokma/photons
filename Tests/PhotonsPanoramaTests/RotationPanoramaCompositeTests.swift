import XCTest
import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import PhotonsPanorama

// MARK: - Shared synthetic fixtures (independent formulas; never calls product mapping)

enum RotationPanoramaTestSupport {

    static func tempDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rotpano782-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: local math (independent from product geometry)

    static func rotMatrix(yaw: Double, pitch: Double, roll: Double) -> [Double] {
        let y = yaw * .pi / 180, p = pitch * .pi / 180, r = roll * .pi / 180
        let cy = cos(y), sy = sin(y), cx = cos(p), sx = sin(p), cz = cos(r), sz = sin(r)
        // Ry(yaw) · Rx(pitch) · Rz(roll)
        let ry = [cy, 0, sy, 0, 1, 0, -sy, 0, cy]
        let rx = [1, 0, 0, 0, cx, -sx, 0, sx, cx]
        let rz = [cz, -sz, 0, sz, cz, 0, 0, 0, 1]
        return mul3(mul3(ry, rx), rz)
    }

    static func mul3(_ a: [Double], _ b: [Double]) -> [Double] {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 {
                r[i * 3 + j] = a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j]
            }
        }
        return r
    }

    static func mulVec3(_ m: [Double], _ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3<Double>(m[0] * v.x + m[1] * v.y + m[2] * v.z,
                      m[3] * v.x + m[4] * v.y + m[5] * v.z,
                      m[6] * v.x + m[7] * v.y + m[8] * v.z)
    }

    static func focal(width: Int, hfov: Double) -> Double {
        Double(width) / 2.0 / tan(hfov * .pi / 360.0)
    }

    static func pose(yaw: Double, pitch: Double, roll: Double,
                     width: Int, height: Int, hfov: Double) -> RotationPose {
        RotationPose(rotation: rotMatrix(yaw: yaw, pitch: pitch, roll: roll),
                     focalPixels: focal(width: width, hfov: hfov), hfovDegrees: hfov)
    }

    // MARK: procedural equirectangular world

    struct World {
        let width = 2048
        let height = 1024
        let rgb: [Float] // linear RGB, 3 per pixel

        init(seed: UInt64) {
            var values = [Float](repeating: 0, count: width * height * 3)
            for y in 0..<height {
                let v = Double(y) + 0.5
                for x in 0..<width {
                    let u = Double(x) + 0.5
                    let coarse = World.valueNoise(u / 44.0, v / 44.0, seed: seed) - 0.5
                    let medium = World.valueNoise(u / 14.0, v / 14.0, seed: seed &+ 11) - 0.5
                    let fine = World.valueNoise(u / 5.0, v / 5.0, seed: seed &+ 23) - 0.5
                    let block = World.hash2(Int(floor(u / 8.0)), Int(floor(v / 8.0)),
                                      seed: seed &+ 37) - 0.5
                    let base = 0.25 + 0.10 * coarse + 0.08 * medium + 0.05 * fine + 0.14 * block
                    let r = base + 0.025 * (World.valueNoise(u / 21.0, v / 21.0, seed: seed &+ 51) - 0.5)
                    let g = base
                    let b = base * 0.92 + 0.03 * (World.valueNoise(u / 17.0, v / 17.0, seed: seed &+ 71) - 0.5)
                    let i = (y * width + x) * 3
                    values[i] = Float(min(0.95, max(0.01, r)))
                    values[i + 1] = Float(min(0.95, max(0.01, g)))
                    values[i + 2] = Float(min(0.95, max(0.01, b)))
                }
            }
            self.rgb = values
        }

        static func mix(_ value: UInt64) -> UInt64 {
            var z = value &+ 0x9E3779B97F4A7C15
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }

        static func hash2(_ ix: Int, _ iy: Int, seed: UInt64) -> Double {
            let ux = UInt64(bitPattern: Int64(ix)) &* 0x9E3779B97F4A7C15
            let uy = UInt64(bitPattern: Int64(iy)) &* 0xC2B2AE3D27D4EB4F
            let h = mix(ux ^ mix(uy ^ seed))
            return Double(h & 0xFFFFFF) / Double(0x1000000)
        }

        static func valueNoise(_ x: Double, _ y: Double, seed: UInt64) -> Double {
            let ix = Int(floor(x)), iy = Int(floor(y))
            let fx = x - Double(ix), fy = y - Double(iy)
            let ux = fx * fx * (3 - 2 * fx)
            let uy = fy * fy * (3 - 2 * fy)
            let a = hash2(ix, iy, seed: seed)
            let b = hash2(ix + 1, iy, seed: seed)
            let c = hash2(ix, iy + 1, seed: seed)
            let d = hash2(ix + 1, iy + 1, seed: seed)
            return (a * (1 - ux) + b * ux) * (1 - uy) + (c * (1 - ux) + d * ux) * uy
        }

        func sample(direction d: SIMD3<Double>) -> (Double, Double, Double) {
            let lon = atan2(d.x, d.z)
            let r = (d.x * d.x + d.z * d.z).squareRoot()
            let lat = atan2(d.y, r)
            var u = (lon + Double.pi) / (2.0 * Double.pi) * Double(width)
            let v = (lat + Double.pi / 2.0) / Double.pi * Double(height)
            u = u.truncatingRemainder(dividingBy: Double(width))
            if u < 0 { u += Double(width) }
            return sampleUV(u: u, v: v)
        }

        func sampleUV(u: Double, v: Double) -> (Double, Double, Double) {
            let fx = u - 0.5
            let fy = min(Double(height) - 1, max(0, v - 0.5))
            let x0 = ((Int(floor(fx)) % width) + width) % width
            let x1 = (x0 + 1) % width
            let tx = fx - floor(fx)
            let y0 = min(height - 1, max(0, Int(floor(fy))))
            let y1 = min(height - 1, y0 + 1)
            let ty = fy - Double(y0)
            func comp(_ channel: Int, _ x: Int, _ y: Int) -> Double {
                Double(rgb[(y * width + x) * 3 + channel])
            }
            func mixc(_ c: Int) -> Double {
                let a = comp(c, x0, y0) * (1 - tx) + comp(c, x1, y0) * tx
                let b = comp(c, x0, y1) * (1 - tx) + comp(c, x1, y1) * tx
                return a * (1 - ty) + b * ty
            }
            return (mixc(0), mixc(1), mixc(2))
        }
    }

    // MARK: sRGB & PNG / TIFF writers

    static func linearToSRGB(_ value: Double) -> Double {
        let c = min(1.0, max(0.0, value))
        if c <= 0.0031308 { return 12.92 * c }
        return 1.055 * pow(c, 1.0 / 2.4) - 0.055
    }

    static func sRGBToLinear(_ value: Double) -> Double {
        let c = min(1.0, max(0.0, value))
        if c <= 0.04045 { return c / 12.92 }
        return pow((c + 0.055) / 1.055, 2.4)
    }

    static func writePNG(rgba: [UInt8], width: Int, height: Int, to url: URL) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw NSError(domain: "fixture", code: 1) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "fixture", code: 2) }
    }

    static func writeFloatTIFF(rgba: [Float], width: Int, height: Int, to url: URL) throws {
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let data = rgba.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else {
            throw NSError(domain: "fixture", code: 3)
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue
            | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let image = CGImage(width: width, height: height, bitsPerComponent: 32, bitsPerPixel: 128,
                                  bytesPerRow: width * 16, space: space, bitmapInfo: info,
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw NSError(domain: "fixture", code: 4) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "fixture", code: 5) }
    }

    /// Renders a source image (linear world → sRGB PNG) using test-local projection formulas.
    @discardableResult
    static func renderSource(world: World, width: Int, height: Int,
                             yaw: Double, pitch: Double, roll: Double, hfov: Double,
                             brightness: Double = 1.0,
                             overlay: ((Double, Double) -> (Double, Double, Double)?)? = nil,
                             to url: URL) throws -> URL {
        let R = rotMatrix(yaw: yaw, pitch: pitch, roll: roll)
        let f = focal(width: width, hfov: hfov)
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let py = Double(y) + 0.5
            for x in 0..<width {
                let px = Double(x) + 0.5
                let dx = (px - Double(width) / 2.0) / f
                let dy = (py - Double(height) / 2.0) / f
                let len = (dx * dx + dy * dy + 1.0).squareRoot()
                let ray = SIMD3<Double>(dx / len, dy / len, 1.0 / len)
                let wd = mulVec3(R, ray)
                var (r, g, b) = world.sample(direction: wd)
                if let overlay, let color = overlay(px, py) {
                    r = color.0; g = color.1; b = color.2
                } else {
                    r *= brightness; g *= brightness; b *= brightness
                }
                let i = (y * width + x) * 4
                rgba[i] = UInt8(min(255, max(0, (linearToSRGB(r) * 255.0).rounded())))
                rgba[i + 1] = UInt8(min(255, max(0, (linearToSRGB(g) * 255.0).rounded())))
                rgba[i + 2] = UInt8(min(255, max(0, (linearToSRGB(b) * 255.0).rounded())))
                rgba[i + 3] = 255
            }
        }
        try writePNG(rgba: rgba, width: width, height: height, to: url)
        return url
    }

    static func writeSolidPNG(r: Double, g: Double, b: Double, width: Int, height: Int, to url: URL) throws {
        let R = UInt8(min(255, max(0, (linearToSRGB(r) * 255).rounded())))
        let G = UInt8(min(255, max(0, (linearToSRGB(g) * 255).rounded())))
        let B = UInt8(min(255, max(0, (linearToSRGB(b) * 255).rounded())))
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4] = R; rgba[i * 4 + 1] = G; rgba[i * 4 + 2] = B; rgba[i * 4 + 3] = 255
        }
        try writePNG(rgba: rgba, width: width, height: height, to: url)
    }

    // MARK: reading output

    static func linearContext() -> CIContext {
        CIContext(options: [.workingColorSpace: PanoramaEngine.linearSpace,
                            .cacheIntermediates: false])
    }

    static func renderLinear(image: CIImage, width: Int, height: Int) -> [Float] {
        var values = [Float](repeating: 0, count: width * height * 4)
        let ctx = linearContext()
        values.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            ctx.render(image, toBitmap: base, rowBytes: width * 16,
                       bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       format: .RGBAf, colorSpace: PanoramaEngine.linearSpace)
        }
        return values
    }

    static func grayRaster(url: URL, workLongSide: Int) throws -> RotationGrayRaster {
        guard let ci = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
            throw NSError(domain: "fixture", code: 6)
        }
        let ext = ci.extent
        let source = try RotationPanoramaSource.read(url: url, assumedHFOVDegrees: 50)
        let scale = min(1.0, Double(workLongSide) / Double(max(source.width, source.height)))
        let w = max(1, Int((Double(source.width) * scale).rounded()))
        let h = max(1, Int((Double(source.height) * scale).rounded()))
        let translated = ci.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
        let scaled = translated.transformed(by: CGAffineTransform(scaleX: Double(w) / Double(ext.width),
                                                                  y: Double(h) / Double(ext.height)))
        var rgba = [Float](repeating: 0, count: w * h * 4)
        let ctx = linearContext()
        rgba.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            ctx.render(scaled, toBitmap: base, rowBytes: w * 16,
                       bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       format: .RGBAf, colorSpace: PanoramaEngine.linearSpace)
        }
        var values = [Double](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Double(max(0, rgba[i * 4]))
            let g = Double(max(0, rgba[i * 4 + 1]))
            let b = Double(max(0, rgba[i * 4 + 2]))
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            values[i] = luma > 0 ? luma.squareRoot() : 0
        }
        return RotationGrayRaster(width: w, height: h, values: values)
    }

    static func sources(from urls: [URL], hfov: Double) throws -> [RotationPanoramaSource] {
        try urls.map { try RotationPanoramaSource.read(url: $0, assumedHFOVDegrees: hfov) }
    }

    static func maskFloats(_ data: Data, count: Int) -> [Float] {
        var arr = [Float](repeating: 0, count: count)
        if data.count == count * 4 {
            _ = arr.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        }
        return arr
    }
}

// MARK: - Composite tests ⑪–⑲

final class RotationPanoramaCompositeTests: XCTestCase {

    private func makePlan(world: RotationPanoramaTestSupport.World,
                          dims: [(yaw: Double, pitch: Double, roll: Double, hfov: Double)],
                          width: Int = 320, height: Int = 240,
                          projection: RotationPanoramaProjection,
                          brightness: [Double]? = nil,
                          overlayIndex: Int? = nil,
                          overlayRect: CGRect? = nil,
                          seamSoftness: Double = 6,
                          matchExposure: Bool = true,
                          outputScale: Double = 0.5) throws -> RotationPanoramaPlan {
        let dir = RotationPanoramaTestSupport.tempDirectory()
        var urls: [URL] = []
        for (i, d) in dims.enumerated() {
            let url = dir.appendingPathComponent("src\(i).png")
            let b = brightness?[i] ?? 1.0
            let overlay: ((Double, Double) -> (Double, Double, Double)?)?
            if i == overlayIndex, let rect = overlayRect {
                overlay = { x, y in
                    if x >= rect.minX && x <= rect.maxX && y >= rect.minY && y <= rect.maxY {
                        return (0.85, 0.02, 0.02)
                    }
                    return nil
                }
            } else {
                overlay = nil
            }
            try RotationPanoramaTestSupport.renderSource(world: world, width: width, height: height,
                                                         yaw: d.yaw, pitch: d.pitch, roll: d.roll,
                                                         hfov: d.hfov, brightness: b,
                                                         overlay: overlay, to: url)
            urls.append(url)
        }
        let sources = try RotationPanoramaTestSupport.sources(from: urls, hfov: dims[0].hfov)
        let poses = dims.enumerated().map { (i, d) in
            RotationPanoramaTestSupport.pose(yaw: d.yaw, pitch: d.pitch, roll: d.roll,
                                             width: width, height: height, hfov: d.hfov)
        }
        var options = RotationPanoramaOptions()
        options.refineFocal = false
        options.matchExposure = matchExposure
        options.seamSoftness = seamSoftness
        options.outputScale = outputScale
        options.workLongSide = 512
        options.assumedHFOVDegrees = dims[0].hfov
        let engine = RotationPanoramaEngine()
        return try engine.plan(sources: sources, poses: poses, projection: projection, options: options)
    }

    // ⑪ 接缝避让 (ICM uses content disagreement)
    func testSeamAvoidsMatchingObject() throws {
        let world = RotationPanoramaTestSupport.World(seed: 782)
        let width = 320, height = 240
        // Frame 0 / frame 1 overlap seam is near the canvas centre; frame 1 sits slightly
        // closer to the centre so its border cost is cheaper there.
        let yaws: [Double] = [-14, 13.95, 42]
        let dir = RotationPanoramaTestSupport.tempDirectory()
        var urls: [URL] = []
        for (i, yaw) in yaws.enumerated() {
            let url = dir.appendingPathComponent("seam\(i).png")
            let overlay: ((Double, Double) -> (Double, Double, Double)?)?
            if i == 1 {
                // Red patch in frame 1 covers the frame-0 side of the seam while leaving the
                // centre pixel itself (frame 1 source x ≈ 98) untouched.
                overlay = { x, y in
                    if x >= 88 && x <= 97.0 && y >= 55 && y <= 185 {
                        return (0.85, 0.02, 0.02)
                    }
                    return nil
                }
            } else {
                overlay = nil
            }
            try RotationPanoramaTestSupport.renderSource(world: world, width: width, height: height,
                                                         yaw: yaw, pitch: 0, roll: 0, hfov: 65,
                                                         overlay: overlay, to: url)
            urls.append(url)
        }
        let sources = try RotationPanoramaTestSupport.sources(from: urls, hfov: 65)
        let poses = yaws.map {
            RotationPanoramaTestSupport.pose(yaw: $0, pitch: 0, roll: 0,
                                             width: width, height: height, hfov: 65)
        }
        let f = poses[0].focalPixels
        let canvas = RotationPanoramaCanvas(projection: .spherical, width: 320, height: 200,
                                            focalPixels: f, originX: 160, originY: 100,
                                            hfovDegrees: 73, vfovDegrees: 45, outputScale: 1.0)
        var options = RotationPanoramaOptions()
        options.refineFocal = false
        options.matchExposure = false
        options.seamSoftness = 0
        options.outputScale = 1.0
        options.workLongSide = 512
        options.knownPoses = poses
        options.knownCanvas = canvas
        let engine = RotationPanoramaEngine()
        let plan = try engine.plan(sources: sources, poses: poses, projection: .spherical,
                                   options: options)
        let cx = plan.maskWidth / 2
        let cy = plan.maskHeight / 2
        let centerLabel = plan.ownership[cy * plan.maskWidth + cx]
        print("SEAM center=(\(cx),\(cy)) label=\(centerLabel) mask=\(plan.maskWidth)x\(plan.maskHeight)")
        // 反向门锚点：V 的 disagreement 项改成常数后，中心保持 frame 1 的最便宜边界代价。
        XCTAssertNotEqual(centerLabel, 1, "接缝应避开移动红方块，mask 中央不应属于帧 1")
    }

    // ⑫ 单位分解（平面 + 球面）
    func testBlendMaskPartitionOfUnity() throws {
        let world = RotationPanoramaTestSupport.World(seed: 782)
        let dimsSpherical: [(yaw: Double, pitch: Double, roll: Double, hfov: Double)] = [
            (0, 0, 0, 65), (28, 0, 0, 65), (56, 0, 0, 65)
        ]
        let dimsPerspective: [(yaw: Double, pitch: Double, roll: Double, hfov: Double)] = [
            (0, 0, 0, 60), (18, 0, 0, 60), (36, 0, 0, 60)
        ]
        for projection in [RotationPanoramaProjection.perspective, .spherical] {
            let dims = projection == .spherical ? dimsSpherical : dimsPerspective
            let plan = try makePlan(world: world, dims: dims, width: 240, height: 180,
                                    projection: projection, seamSoftness: 6,
                                    matchExposure: false, outputScale: 0.5)
            let n = plan.sources.count
            XCTAssertEqual(plan.blendMasks.count, n)
            let maskCount = plan.maskWidth * plan.maskHeight
            for data in plan.blendMasks {
                XCTAssertEqual(data.count, maskCount * 4)
            }
            let floats = plan.blendMasks.map {
                RotationPanoramaTestSupport.maskFloats($0, count: maskCount)
            }
            let maskScale = min(1.0, 1024.0 / Double(max(plan.canvas.width, plan.canvas.height)))
            var coveredCount = 0
            var uncoveredCount = 0
            for my in 0..<plan.maskHeight {
                let cy = (Double(my) + 0.5) / maskScale
                for mx in 0..<plan.maskWidth {
                    let cx = (Double(mx) + 0.5) / maskScale
                    let p = my * plan.maskWidth + mx
                    var covered = false
                    for i in 0..<n {
                        if let sp = RotationPanoramaGeometry.sourcePoint(
                            forCanvasPoint: CGPoint(x: cx, y: cy), pose: plan.poses[i],
                            source: plan.sources[i], canvas: plan.canvas) {
                            if sp.x >= 0 && sp.x <= CGFloat(plan.sources[i].width)
                                && sp.y >= 0 && sp.y <= CGFloat(plan.sources[i].height) {
                                covered = true
                                break
                            }
                        }
                    }
                    if covered {
                        coveredCount += 1
                        let sum = floats.reduce(0.0) { $0 + Double($1[p]) }
                        XCTAssertEqual(sum, 1.0, accuracy: 1e-4,
                                       "投影 \(projection) 像素 (\(mx),\(my)) 权重和 \(sum)")
                    } else {
                        uncoveredCount += 1
                        for i in 0..<n {
                            XCTAssertEqual(floats[i][p], 0, accuracy: 1e-7)
                        }
                    }
                }
            }
            XCTAssertGreaterThan(coveredCount, 100)
            XCTAssertGreaterThan(uncoveredCount, 0)
        }
    }

    // ⑬ 曝光增益
    func testExposureGainMatching() throws {
        let world = RotationPanoramaTestSupport.World(seed: 782)
        let dims2: [(yaw: Double, pitch: Double, roll: Double, hfov: Double)] = [
            (0, 0, 0, 65), (20, 0, 0, 65)
        ]
        let bright = try makePlan(world: world, dims: dims2, width: 200, height: 150,
                                  projection: .spherical, brightness: [1.0, 1.25],
                                  seamSoftness: 0, matchExposure: true, outputScale: 0.5)
        XCTAssertEqual(bright.exposureGains.count, 2)
        XCTAssertEqual(bright.exposureGains[0], 1.0, accuracy: 1e-9)
        let ratio = bright.exposureGains[0] / bright.exposureGains[1]
        XCTAssertEqual(ratio, 1.25, accuracy: 0.03, "gain0/gain1=\(ratio) gains=\(bright.exposureGains)")

        let off = try makePlan(world: world, dims: dims2, width: 200, height: 150,
                               projection: .spherical, brightness: [1.0, 1.25],
                               seamSoftness: 0, matchExposure: false, outputScale: 0.5)
        XCTAssertEqual(off.exposureGains, [1.0, 1.0])

        let noOverlap: [(yaw: Double, pitch: Double, roll: Double, hfov: Double)] = [
            (0, 0, 0, 40), (160, 0, 0, 40)
        ]
        let disjoint = try makePlan(world: world, dims: noOverlap, width: 160, height: 120,
                                    projection: .spherical, seamSoftness: 0,
                                    matchExposure: true, outputScale: 0.1)
        XCTAssertEqual(disjoint.exposureGains, [1.0, 1.0])
    }

    // ⑭ 合成几何（三投影 + 球面 360 吸附）
    func testCompositeGeometryThreeProjections() throws {
        let world = RotationPanoramaTestSupport.World(seed: 782)
        let dims: [(yaw: Double, pitch: Double, roll: Double, hfov: Double)] = [
            (0, 0, 0, 60), (18, 8, 3, 60), (36, -5, -2, 60)
        ]
        let width = 240, height = 180
        let dir = RotationPanoramaTestSupport.tempDirectory()
        var urls: [URL] = []
        for (i, d) in dims.enumerated() {
            let url = dir.appendingPathComponent("geo\(i).png")
            try RotationPanoramaTestSupport.renderSource(world: world, width: width, height: height,
                                                         yaw: d.yaw, pitch: d.pitch, roll: d.roll,
                                                         hfov: d.hfov, to: url)
            urls.append(url)
        }
        let sources = try RotationPanoramaTestSupport.sources(from: urls, hfov: 60)
        let poses = dims.map {
            RotationPanoramaTestSupport.pose(yaw: $0.yaw, pitch: $0.pitch, roll: $0.roll,
                                             width: width, height: height, hfov: $0.hfov)
        }
        let engine = RotationPanoramaEngine()
        for projection in RotationPanoramaProjection.allCases {
            let canvas = try RotationPanoramaGeometry.fitCanvas(sources: sources, poses: poses,
                                                                projection: projection, outputScale: 1.0)
            var options = RotationPanoramaOptions()
            options.refineFocal = false
            options.matchExposure = false
            options.seamSoftness = 6
            options.outputScale = 1.0
            options.workLongSide = 512
            options.knownPoses = poses
            options.knownCanvas = canvas
            let plan = try engine.plan(sources: sources, poses: poses, projection: projection,
                                       options: options)
            let outputScale = 0.5
            let image = try engine.composite(plan, outputScale: outputScale)
            let ratio = outputScale / plan.canvas.outputScale
            let outW = max(1, Int(ceil(Double(plan.canvas.width) * ratio)))
            let outH = max(1, Int(ceil(Double(plan.canvas.height) * ratio)))
            XCTAssertEqual(Int(image.extent.width), outW)
            XCTAssertEqual(Int(image.extent.height), outH)
            let un = RotationPanoramaEngine.unpremultiplied(image)
            let pixels = RotationPanoramaTestSupport.renderLinear(image: un, width: outW, height: outH)
            let fOut = plan.canvas.focalPixels * ratio
            let originX = plan.canvas.originX * ratio
            let originY = plan.canvas.originY * ratio
            var errors: [Double] = []
            var sampled = 0
            let columns = 6
            let rows = 5
            for r in 0..<rows {
                for c in 0..<columns {
                    let x = 8 + Int((Double(outW - 16) * (Double(c) + 0.5) / Double(columns)))
                    let y = 8 + Int((Double(outH - 16) * (Double(r) + 0.5) / Double(rows)))
                    let cx = Double(x) + 0.5
                    let cy = Double(y) + 0.5
                    let u = cx - originX
                    let v = cy - originY
                    let dir3: SIMD3<Double>
                    switch projection {
                    case .perspective:
                        let raw = SIMD3<Double>(u / fOut, v / fOut, 1.0)
                        dir3 = raw / (raw.x * raw.x + raw.y * raw.y + raw.z * raw.z).squareRoot()
                    case .cylindrical:
                        let lambda = u / fOut
                        let raw = SIMD3<Double>(sin(lambda), v / fOut, cos(lambda))
                        dir3 = raw / (raw.x * raw.x + raw.y * raw.y + raw.z * raw.z).squareRoot()
                    case .spherical:
                        let lambda = u / fOut
                        let phi = v / fOut
                        dir3 = SIMD3<Double>(sin(lambda) * cos(phi), sin(phi), cos(lambda) * cos(phi))
                    }
                    let expected = world.sample(direction: dir3)
                    let idx = (y * outW + x) * 4
                    let alpha = Double(pixels[idx + 3])
                    guard alpha >= 0.98 else { continue }
                    let rr = Double(pixels[idx]), gg = Double(pixels[idx + 1]), bb = Double(pixels[idx + 2])
                    let dr = abs(rr - expected.0)
                    let dg = abs(gg - expected.1)
                    let db = abs(bb - expected.2)
                    let err = (dr + dg + db) / 3.0
                    errors.append(err)
                    sampled += 1
                }
            }
            XCTAssertGreaterThanOrEqual(sampled, 20, "\(projection) 覆盖内采样不足")
            let meanErr = errors.reduce(0, +) / Double(errors.count)
            let maxErr = errors.max() ?? 1
            print("COMPOSITE_GEOM \(projection) samples=\(sampled) mean=\(meanErr) max=\(maxErr) canvas=\(outW)x\(outH)")
            XCTAssertLessThanOrEqual(meanErr, 0.02, "\(projection) 平均误差 \(meanErr)")
            XCTAssertLessThanOrEqual(maxErr, 0.05, "\(projection) 最大误差 \(maxErr)")
        }

        // 球面 360° 吸附画布
        let fullYaws: [Double] = [0, 60, 120, 180, 240, 300]
        var fullURLs: [URL] = []
        let fullW = 320, fullH = 240
        for (i, yawValue) in fullYaws.enumerated() {
            let url = dir.appendingPathComponent("full\(i).png")
            try RotationPanoramaTestSupport.renderSource(world: world, width: fullW, height: fullH,
                                                         yaw: yawValue, pitch: 0, roll: 0,
                                                         hfov: 70, to: url)
            fullURLs.append(url)
        }
        let fullSources = try RotationPanoramaTestSupport.sources(from: fullURLs, hfov: 70)
        let fullPoses = fullYaws.map {
            RotationPanoramaTestSupport.pose(yaw: $0, pitch: 0, roll: 0,
                                             width: fullW, height: fullH, hfov: 70)
        }
        let fullCanvas = try RotationPanoramaGeometry.fitCanvas(sources: fullSources, poses: fullPoses,
                                                                projection: .spherical, outputScale: 1.0)
        XCTAssertEqual(fullCanvas.width, Int((2.0 * Double.pi * fullCanvas.focalPixels).rounded()))
        XCTAssertTrue(fullCanvas.hfovDegrees >= 359 && fullCanvas.hfovDegrees <= 361)
        var fullOptions = RotationPanoramaOptions()
        fullOptions.refineFocal = false
        fullOptions.matchExposure = false
        fullOptions.seamSoftness = 6
        fullOptions.outputScale = 1.0
        fullOptions.workLongSide = 512
        fullOptions.knownPoses = fullPoses
        fullOptions.knownCanvas = fullCanvas
        let fullPlan = try engine.plan(sources: fullSources, poses: fullPoses, projection: .spherical,
                                       options: fullOptions)
        let fullImage = try engine.composite(fullPlan, outputScale: 0.5)
        let fullUn = RotationPanoramaEngine.unpremultiplied(fullImage)
        let fw = Int(fullImage.extent.width), fh = Int(fullImage.extent.height)
        let fullPixels = RotationPanoramaTestSupport.renderLinear(image: fullUn, width: fw, height: fh)
        let ratio = 0.5 / fullPlan.canvas.outputScale
        let fOut = fullPlan.canvas.focalPixels * ratio
        let ox = fullPlan.canvas.originX * ratio
        let oy = fullPlan.canvas.originY * ratio
        var fullErrors: [Double] = []
        for i in 0..<30 {
            let x = 8 + Int(Double(fw - 16) * (Double(i) + 0.5) / 30.0)
            let y = fh / 2 + (i % 3) * 4 - 4
            guard y >= 8, y < fh - 8 else { continue }
            let u = Double(x) + 0.5 - ox
            let v = Double(y) + 0.5 - oy
            let lambda = u / fOut
            let phi = v / fOut
            let dir3 = SIMD3<Double>(sin(lambda) * cos(phi), sin(phi), cos(lambda) * cos(phi))
            let expected = world.sample(direction: dir3)
            let idx = (y * fw + x) * 4
            guard Double(fullPixels[idx + 3]) >= 0.98 else { continue }
            let dr = abs(Double(fullPixels[idx]) - expected.0)
            let dg = abs(Double(fullPixels[idx + 1]) - expected.1)
            let db = abs(Double(fullPixels[idx + 2]) - expected.2)
            let err = (dr + dg + db) / 3.0
            fullErrors.append(err)
        }
        XCTAssertGreaterThanOrEqual(fullErrors.count, 20)
        let fullMean = fullErrors.reduce(0, +) / Double(fullErrors.count)
        let fullMax = fullErrors.max() ?? 1
        print("COMPOSITE_360 samples=\(fullErrors.count) mean=\(fullMean) max=\(fullMax) canvas=\(fw)x\(fh)")
        XCTAssertLessThanOrEqual(fullMean, 0.02)
        XCTAssertLessThanOrEqual(fullMax, 0.05)
    }

    // ⑮ 方向不翻
    func testOrientationTopBlackBottomWhite() throws {
        let dir = RotationPanoramaTestSupport.tempDirectory()
        let size = 64
        var rgba = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let value: UInt8 = y < size / 2 ? 0 : 255
                let i = (y * size + x) * 4
                rgba[i] = value; rgba[i + 1] = value; rgba[i + 2] = value; rgba[i + 3] = 255
            }
        }
        let url = dir.appendingPathComponent("topblack.png")
        try RotationPanoramaTestSupport.writePNG(rgba: rgba, width: size, height: size, to: url)
        let hfov = 20.0
        let f = RotationPanoramaTestSupport.focal(width: size, hfov: hfov)
        let source = try RotationPanoramaSource.read(url: url, assumedHFOVDegrees: hfov)
        let pose = RotationPose(rotation: [1, 0, 0, 0, 1, 0, 0, 0, 1], focalPixels: f, hfovDegrees: hfov)
        let engine = RotationPanoramaEngine()
        for projection in RotationPanoramaProjection.allCases {
            let canvas = RotationPanoramaCanvas(projection: projection, width: size, height: size,
                                                focalPixels: f, originX: Double(size) / 2.0,
                                                originY: Double(size) / 2.0, hfovDegrees: hfov,
                                                vfovDegrees: hfov, outputScale: 1.0)
            var options = RotationPanoramaOptions()
            options.refineFocal = false
            options.matchExposure = false
            options.seamSoftness = 0
            options.knownCanvas = canvas
            let plan = try engine.plan(sources: [source], poses: [pose], projection: projection,
                                       options: options)
            let image = try engine.composite(plan, outputScale: 1.0)
            let w = Int(image.extent.width), h = Int(image.extent.height)
            let pixels = RotationPanoramaTestSupport.renderLinear(image: image, width: w, height: h)
            let centerX = w / 2
            let topIdx = (0 * w + centerX) * 4
            let bottomIdx = ((h - 1) * w + centerX) * 4
            XCTAssertLessThan(Double(pixels[topIdx]), 0.05, "\(projection) 顶行应黑")
            XCTAssertGreaterThan(Double(pixels[bottomIdx]), 0.8, "\(projection) 底行应白")
        }
    }

    // ⑯ HDR 线性保留
    func testHDRLinearPreserved() throws {
        let dir = RotationPanoramaTestSupport.tempDirectory()
        let size = 64
        var rgba = [Float](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let inCenter = x >= 24 && x < 40 && y >= 24 && y < 40
                let v: Float = inCenter ? 4.0 : 0.2
                let i = (y * size + x) * 4
                rgba[i] = v; rgba[i + 1] = v; rgba[i + 2] = v; rgba[i + 3] = 1
            }
        }
        let url = dir.appendingPathComponent("hdr.tiff")
        try RotationPanoramaTestSupport.writeFloatTIFF(rgba: rgba, width: size, height: size, to: url)
        let hfov = 60.0
        let f = RotationPanoramaTestSupport.focal(width: size, hfov: hfov)
        let source = try RotationPanoramaSource.read(url: url, assumedHFOVDegrees: hfov)
        XCTAssertEqual(source.width, size)
        XCTAssertEqual(source.height, size)
        let pose = RotationPose(rotation: [1, 0, 0, 0, 1, 0, 0, 0, 1], focalPixels: f, hfovDegrees: hfov)
        let canvas = RotationPanoramaCanvas(projection: .perspective, width: size, height: size,
                                            focalPixels: f, originX: Double(size) / 2,
                                            originY: Double(size) / 2, hfovDegrees: hfov,
                                            vfovDegrees: hfov, outputScale: 1.0)
        var options = RotationPanoramaOptions()
        options.refineFocal = false
        options.matchExposure = false
        options.seamSoftness = 0
        options.knownCanvas = canvas
        let engine = RotationPanoramaEngine()
        let plan = try engine.plan(sources: [source], poses: [pose], projection: .perspective,
                                   options: options)
        let image = try engine.composite(plan, outputScale: 1.0)
        let pixels = RotationPanoramaTestSupport.renderLinear(image: image, width: size, height: size)
        let center = ((size / 2) * size + size / 2) * 4
        let v = Double(pixels[center])
        print("HDR_CENTER value=\(v)")
        XCTAssertGreaterThan(v, 3.5)
        XCTAssertLessThan(v, 4.5)
    }

    // ⑰ 取消 / 上限
    func testCancellationAndLimits() throws {
        let engine = RotationPanoramaEngine()
        let cancelled = PanoramaCancellation()
        cancelled.cancel()
        let missing = [URL(fileURLWithPath: "/nonexistent/782-a.png"),
                       URL(fileURLWithPath: "/nonexistent/782-b.png")]
        XCTAssertThrowsError(try engine.analyze(urls: missing, cancellation: cancelled)) { error in
            XCTAssertTrue(error is CancellationError, "analyze 应抛 CancellationError，实际 \(error)")
        }

        let world = RotationPanoramaTestSupport.World(seed: 782)
        let dir = RotationPanoramaTestSupport.tempDirectory()
        let url = dir.appendingPathComponent("cancel.png")
        try RotationPanoramaTestSupport.renderSource(world: world, width: 64, height: 48,
                                                     yaw: 0, pitch: 0, roll: 0, hfov: 60, to: url)
        let source = try RotationPanoramaSource.read(url: url, assumedHFOVDegrees: 60)
        let pose = RotationPanoramaTestSupport.pose(yaw: 0, pitch: 0, roll: 0,
                                                    width: 64, height: 48, hfov: 60)
        var options = RotationPanoramaOptions()
        options.refineFocal = false
        options.matchExposure = false
        options.workLongSide = 512
        let plan = try engine.plan(sources: [source], poses: [pose], projection: .perspective,
                                   options: options)
        // 删除源文件后，预取消的 composite 必须在读取输入前退出。
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try engine.composite(plan, cancellation: cancelled)) { error in
            XCTAssertTrue(error is CancellationError, "composite 应抛 CancellationError，实际 \(error)")
        }

        // 6 亿像素上限：40000×40000 单帧透视画布
        let bigSource = RotationPanoramaSource(url: URL(fileURLWithPath: "/nonexistent/big.png"),
                                               width: 40000, height: 40000, isRAW: false,
                                               initialHFOVDegrees: 60, focalFromEXIF: false)
        let bigPose = RotationPanoramaTestSupport.pose(yaw: 0, pitch: 0, roll: 0,
                                                       width: 40000, height: 40000, hfov: 60)
        XCTAssertThrowsError(try RotationPanoramaGeometry.fitCanvas(sources: [bigSource],
                                                                    poses: [bigPose],
                                                                    projection: .perspective,
                                                                    outputScale: 1.0)) { error in
            XCTAssertTrue(error is PanoramaFailure, "超 6 亿像素应抛 PanoramaFailure，实际 \(error)")
        }
        XCTAssertThrowsError(try RotationPanoramaGeometry.fitCanvas(sources: [source],
                                                                    poses: [pose],
                                                                    projection: .perspective,
                                                                    outputScale: 0.0)) { error in
            XCTAssertTrue(error is PanoramaFailure)
        }
        XCTAssertThrowsError(try engine.composite(plan, outputScale: 0.0)) { error in
            XCTAssertTrue(error is PanoramaFailure)
        }
    }

    // Extra: 1000×500 两帧合成耗时（规格 §2.3 性能记录，不设严格门，仅断言 ≤ 30 s）
    func testCompositePerformanceTwoFrames1000x500() throws {
        let world = RotationPanoramaTestSupport.World(seed: 782)
        let dir = RotationPanoramaTestSupport.tempDirectory()
        let width = 480, height = 360
        let yaws = [-10.0, 10.0]
        var urls: [URL] = []
        for (i, yaw) in yaws.enumerated() {
            let url = dir.appendingPathComponent("perf\(i).png")
            try RotationPanoramaTestSupport.renderSource(world: world, width: width, height: height,
                                                         yaw: yaw, pitch: 0, roll: 0, hfov: 70, to: url)
            urls.append(url)
        }
        let sources = try RotationPanoramaTestSupport.sources(from: urls, hfov: 70)
        let poses = yaws.map {
            RotationPanoramaTestSupport.pose(yaw: $0, pitch: 0, roll: 0,
                                             width: width, height: height, hfov: 70)
        }
        let canvas = RotationPanoramaCanvas(projection: .spherical, width: 1000, height: 500,
                                            focalPixels: 700, originX: 500, originY: 250,
                                            hfovDegrees: 360, vfovDegrees: 180, outputScale: 1.0)
        var options = RotationPanoramaOptions()
        options.refineFocal = false
        options.matchExposure = false
        options.seamSoftness = 6
        options.outputScale = 1.0
        options.workLongSide = 800
        options.knownPoses = poses
        options.knownCanvas = canvas
        let engine = RotationPanoramaEngine()
        let plan = try engine.plan(sources: sources, poses: poses, projection: .spherical,
                                   options: options)
        let started = Date()
        let image = try engine.composite(plan, outputScale: 1.0)
        let elapsed = Date().timeIntervalSince(started)
        print("PERF_COMPOSITE_1000x500 elapsed=\(elapsed)")
        XCTAssertEqual(Int(image.extent.width), 1000)
        XCTAssertEqual(Int(image.extent.height), 500)
        XCTAssertLessThanOrEqual(elapsed, 30.0)
    }

    // ⑲ 预览
    func testRenderPreview() throws {
        let world = RotationPanoramaTestSupport.World(seed: 782)
        let dims: [(yaw: Double, pitch: Double, roll: Double, hfov: Double)] = [
            (0, 0, 0, 65), (28, 0, 0, 65), (56, 0, 0, 65)
        ]
        let plan = try makePlan(world: world, dims: dims, width: 160, height: 120,
                                projection: .spherical, seamSoftness: 4,
                                matchExposure: false, outputScale: 0.5)
        let engine = RotationPanoramaEngine()
        let cg = try engine.renderPreview(plan)
        XCTAssertGreaterThan(cg.width, 0)
        XCTAssertGreaterThan(cg.height, 0)
        XCTAssertLessThanOrEqual(max(cg.width, cg.height), 1024)
        let small = try engine.renderPreview(plan, maxLongSide: 64)
        XCTAssertLessThanOrEqual(max(small.width, small.height), 64)
        XCTAssertGreaterThan(small.width, 0)
    }
}
