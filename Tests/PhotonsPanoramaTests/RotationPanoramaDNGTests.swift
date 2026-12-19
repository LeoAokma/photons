import XCTest
import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import PhotonsPanorama
import PhotonsCore

final class RotationPanoramaDNGTests: XCTestCase {

    // MARK: - shared fixture

    private static let sharedWorld = RotationPanoramaTestSupport.World(seed: 783)

    private func temporaryDirectory(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rotpano783-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func linearContext() -> CIContext {
        CIContext(options: [.workingColorSpace: RotationPanoramaEngine.linearSpace,
                            .cacheIntermediates: false])
    }

    private struct Fixture {
        let dir: URL
        let urls: [URL]
        let plan: RotationPanoramaPlan
    }

    private func makeFixture(projection: RotationPanoramaProjection = .perspective,
                             frames: Int = 2,
                             outputScale: Double = 0.5) throws -> Fixture {
        let dir = try temporaryDirectory("fixture")
        let width = 480, height = 320
        let defs: [(yaw: Double, pitch: Double, roll: Double, hfov: Double)]
        switch frames {
        case 1:
            defs = [(0, 0, 0, 65)]
        default:
            defs = [(0, 0, 0, 65), (25, 0, 0, 65)]
        }
        var urls: [URL] = []
        for (i, d) in defs.enumerated() {
            let url = dir.appendingPathComponent("frame-\(i).png")
            try RotationPanoramaTestSupport.renderSource(
                world: Self.sharedWorld, width: width, height: height,
                yaw: d.yaw, pitch: d.pitch, roll: d.roll, hfov: d.hfov, to: url)
            urls.append(url)
        }
        let sources = try RotationPanoramaTestSupport.sources(from: urls, hfov: 65)
        let poses = defs.map {
            RotationPanoramaTestSupport.pose(yaw: $0.yaw, pitch: $0.pitch, roll: $0.roll,
                                             width: width, height: height, hfov: $0.hfov)
        }
        var options = RotationPanoramaOptions()
        options.refineFocal = false
        options.matchExposure = true
        options.seamSoftness = 4
        options.outputScale = outputScale
        options.workLongSide = 512
        options.assumedHFOVDegrees = 65
        let plan = try RotationPanoramaEngine().plan(sources: sources, poses: poses,
                                                     projection: projection, options: options)
        return Fixture(dir: dir, urls: urls, plan: plan)
    }

    // MARK: - rendering / sampling helpers

    private func imageFromPixels(_ pixels: [Float], _ width: Int, _ height: Int) -> CIImage {
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(bitmapData: data, bytesPerRow: width * 16,
                       size: CGSize(width: width, height: height),
                       format: .RGBAf, colorSpace: RotationPanoramaEngine.linearSpace)
    }

    private func renderLinear(_ image: CIImage, width: Int, height: Int) -> [Float] {
        var values = [Float](repeating: 0, count: width * height * 4)
        values.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            linearContext().render(image, toBitmap: base, rowBytes: width * 16,
                                   bounds: CGRect(x: 0, y: 0, width: width, height: height),
                                   format: .RGBAf, colorSpace: RotationPanoramaEngine.linearSpace)
        }
        return values
    }

    private func compositePixels(_ plan: RotationPanoramaPlan) throws -> (width: Int, height: Int, rgba: [Float]) {
        let composed = try RotationPanoramaEngine().composite(plan)
        let un = RotationPanoramaEngine.unpremultiplied(composed)
        let w = plan.canvas.width, h = plan.canvas.height
        return (w, h, renderLinear(un, width: w, height: h))
    }

    /// CIRAWFilter readback with every tone/detail/lens switch pinned off (linear RGBAf).
    private func decodeLinearDNG(_ url: URL) throws -> (width: Int, height: Int, rgba: [Float]) {
        guard let filter = CIRAWFilter(imageURL: url) else {
            throw PanoramaFailure("CIRAWFilter 无法打开 \(url.lastPathComponent)")
        }
        filter.boostAmount = 0
        filter.boostShadowAmount = 0
        filter.isGamutMappingEnabled = false
        if filter.isLensCorrectionSupported { filter.isLensCorrectionEnabled = false }
        filter.exposure = 0
        if filter.isLocalToneMapSupported { filter.localToneMapAmount = 0 }
        if filter.isSharpnessSupported { filter.sharpnessAmount = 0 }
        if filter.isLuminanceNoiseReductionSupported { filter.luminanceNoiseReductionAmount = 0 }
        if filter.isColorNoiseReductionSupported { filter.colorNoiseReductionAmount = 0 }
        guard let output = filter.outputImage else {
            throw PanoramaFailure("CIRAWFilter 无输出：\(url.lastPathComponent)")
        }
        let extent = output.extent
        let w = Int(extent.width.rounded())
        let h = Int(extent.height.rounded())
        let translated = extent.origin == .zero ? output
            : output.transformed(by: CGAffineTransform(translationX: -extent.origin.x,
                                                        y: -extent.origin.y))
        return (w, h, renderLinear(translated, width: w, height: h))
    }

    private func sampleRGB(_ rgba: [Float], width: Int, height: Int,
                            x: Double, y: Double) -> (Double, Double, Double) {
        let fx = x - 0.5, fy = y - 0.5
        var x0 = 0, x1 = 0, y0 = 0, y1 = 0
        var tx = 0.0, ty = 0.0
        if fx <= 0 {
            x0 = 0; x1 = 0; tx = 0
        } else if fx >= Double(width - 1) {
            x0 = width - 1; x1 = width - 1; tx = 0
        } else {
            x0 = Int(fx); x1 = x0 + 1; tx = fx - Double(x0)
        }
        if fy <= 0 {
            y0 = 0; y1 = 0; ty = 0
        } else if fy >= Double(height - 1) {
            y0 = height - 1; y1 = height - 1; ty = 0
        } else {
            y0 = Int(fy); y1 = y0 + 1; ty = fy - Double(y0)
        }
        let i00 = (y0 * width + x0) * 4
        let i10 = (y0 * width + x1) * 4
        let i01 = (y1 * width + x0) * 4
        let i11 = (y1 * width + x1) * 4
        let w00 = (1 - tx) * (1 - ty), w10 = tx * (1 - ty)
        let w01 = (1 - tx) * ty, w11 = tx * ty
        func comp(_ o: Int) -> Double {
            w00 * Double(rgba[i00 + o]) + w10 * Double(rgba[i10 + o])
                + w01 * Double(rgba[i01 + o]) + w11 * Double(rgba[i11 + o])
        }
        return (comp(0), comp(1), comp(2))
    }

    private func maskSums(_ plan: RotationPanoramaPlan) -> [Float] {
        let count = plan.maskWidth * plan.maskHeight
        var sums = [Float](repeating: 0, count: count)
        for data in plan.blendMasks {
            guard data.count == count * 4 else { continue }
            var arr = [Float](repeating: 0, count: count)
            _ = arr.withUnsafeMutableBytes { data.copyBytes(to: $0) }
            for i in 0..<count { sums[i] += arr[i] }
        }
        return sums
    }

    private func maskValue(_ plan: RotationPanoramaPlan, sums: [Float],
                           canvasX cx: Double, canvasY cy: Double) -> Double {
        let maskW = plan.maskWidth, maskH = plan.maskHeight
        let maskScale = min(1.0, 1024.0 / Double(max(plan.canvas.width, plan.canvas.height)))
        let fx = cx * maskScale - 0.5
        let fy = cy * maskScale - 0.5
        var x0 = 0, x1 = 0, y0 = 0, y1 = 0
        var tx = 0.0, ty = 0.0
        if fx <= 0 {
            x0 = 0; x1 = 0; tx = 0
        } else if fx >= Double(maskW - 1) {
            x0 = maskW - 1; x1 = maskW - 1; tx = 0
        } else {
            x0 = Int(fx); x1 = x0 + 1; tx = fx - Double(x0)
        }
        if fy <= 0 {
            y0 = 0; y1 = 0; ty = 0
        } else if fy >= Double(maskH - 1) {
            y0 = maskH - 1; y1 = maskH - 1; ty = 0
        } else {
            y0 = Int(fy); y1 = y0 + 1; ty = fy - Double(y0)
        }
        let i00 = y0 * maskW + x0, i10 = y0 * maskW + x1
        let i01 = y1 * maskW + x0, i11 = y1 * maskW + x1
        return (1 - tx) * (1 - ty) * Double(sums[i00]) + tx * (1 - ty) * Double(sums[i10])
            + (1 - tx) * ty * Double(sums[i01]) + tx * ty * Double(sums[i11])
    }

    /// Candidate canvas points at pixel centres (x + 0.5, y + 0.5) where mask sum > threshold.
    private func coveredPoints(_ plan: RotationPanoramaPlan, minimum: Double = 0.99,
                               count: Int = 8) -> [(x: Double, y: Double)] {
        let sums = maskSums(plan)
        let w = plan.canvas.width, h = plan.canvas.height
        var points: [(Double, Double)] = []
        let cols = 7, rows = 6
        for r in 0..<rows {
            for c in 0..<cols {
                let px = max(4, min(w - 5, Int(Double(w - 8) * (Double(c) + 0.5) / Double(cols)) + 4))
                let py = max(4, min(h - 5, Int(Double(h - 8) * (Double(r) + 0.5) / Double(rows)) + 4))
                let cx = Double(px) + 0.5, cy = Double(py) + 0.5
                if maskValue(plan, sums: sums, canvasX: cx, canvasY: cy) > minimum {
                    points.append((cx, cy))
                    if points.count >= count { return points }
                }
            }
        }
        return points
    }

    // MARK: - image metadata helpers

    private func mutableMetadata(_ source: CGImageSource) -> CGMutableImageMetadata? {
        guard let raw = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return nil }
        guard let copy = CGImageMetadataCreateMutableCopy(raw) else { return nil }
        _ = CGImageMetadataRegisterNamespaceForPrefix(
            copy, PhotonsPanoramaLabel.namespace as CFString,
            PhotonsPanoramaLabel.prefix as CFString, nil)
        return copy
    }

    private func imageTypeLabel(_ source: CGImageSource) -> String? {
        guard let meta = mutableMetadata(source) else { return nil }
        return CGImageMetadataCopyStringValueWithPath(
            meta, nil, PhotonsPanoramaLabel.path as CFString) as String?
    }

    private func userComment(_ source: CGImageSource) -> String? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else { return nil }
        guard let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        else { return nil }
        return exif[kCGImagePropertyExifUserComment as String] as? String
    }

    private func trimmedComment(_ value: String?) -> String {
        guard var s = value else { return "" }
        while s.hasSuffix("\0") { s.removeLast() }
        return s
    }

    private func property(_ properties: [CFString: Any], _ name: String) -> Any? {
        if let value = properties[name as CFString] { return value }
        if let tiff = properties[kCGImagePropertyTIFFDictionary as CFString] as? [CFString: Any],
           let value = tiff[name as CFString] {
            return value
        }
        return nil
    }

    private func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    // MARK: - ① ② container tags + pixel readback

    func testDNGTagsAndPixelReadback() throws {
        let fixture = try makeFixture()
        let plan = fixture.plan
        let out = fixture.dir.appendingPathComponent("pano.dng")
        try RotationPanoramaDNG.write(plan: plan, to: out)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))

        // ① container tags
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual((properties[kCGImagePropertyPixelWidth as CFString] as? NSNumber)?.intValue,
                       plan.canvas.width, "properties=\(properties)")
        XCTAssertEqual((properties[kCGImagePropertyPixelHeight as CFString] as? NSNumber)?.intValue,
                       plan.canvas.height, "properties=\(properties)")
        let bits = property(properties, "BitsPerSample") ?? properties["Depth" as CFString]
        if let number = bits as? NSNumber {
            XCTAssertEqual(number.intValue, 16)
        } else if let list = bits as? [NSNumber] {
            XCTAssertEqual(list.map(\.intValue), [16, 16, 16])
        } else {
            XCTFail("缺少 BitsPerSample: \(properties)")
        }
        XCTAssertEqual(intValue(property(properties, "PhotometricInterpretation")), 34892,
                       "properties=\(properties)")
        XCTAssertEqual(intValue(property(properties, "Compression")), 7,
                       "properties=\(properties)")

        // ② pixel readback
        let decoded = try decodeLinearDNG(out)
        XCTAssertEqual(decoded.width, plan.canvas.width)
        XCTAssertEqual(decoded.height, plan.canvas.height)
        let composed = try compositePixels(plan)
        let points = coveredPoints(plan, count: 8)
        XCTAssertGreaterThanOrEqual(points.count, 5, "覆盖点不足：\(points.count)")
        var maxDelta = 0.0
        for p in points {
            let expected = sampleRGB(composed.rgba, width: composed.width, height: composed.height,
                                     x: p.x, y: p.y)
            let actual = sampleRGB(decoded.rgba, width: decoded.width, height: decoded.height,
                                   x: p.x, y: p.y)
            for (a, e) in [(actual.0, expected.0), (actual.1, expected.1), (actual.2, expected.2)] {
                let delta = abs(a - e)
                maxDelta = max(maxDelta, delta)
                XCTAssertTrue(delta <= 0.03 || delta <= 0.05 * abs(e),
                              "点(\(p.x),\(p.y)) 读回 \(a) 期望 \(e) 差 \(delta)")
            }
        }
        print("DNG_READBACK canvas=\(plan.canvas.width)x\(plan.canvas.height) points=\(points.count) maxDelta=\(maxDelta)")

        // Uncovered perspective corners (if any) must read near zero.
        let sums = maskSums(plan)
        let w = plan.canvas.width, h = plan.canvas.height
        let corners: [(Int, Int)] = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
        for (x, y) in corners {
            let mask = maskValue(plan, sums: sums,
                                 canvasX: Double(x) + 0.5, canvasY: Double(y) + 0.5)
            if mask < 0.01 {
                let rgb = sampleRGB(decoded.rgba, width: decoded.width, height: decoded.height,
                                    x: Double(x) + 0.5, y: Double(y) + 0.5)
                XCTAssertLessThan(abs(rgb.0), 0.005)
                XCTAssertLessThan(abs(rgb.1), 0.005)
                XCTAssertLessThan(abs(rgb.2), 0.005)
            }
        }
    }

    // MARK: - ③ manifest round trip / missing manifest

    func testManifestRoundTripAndMissingManifest() throws {
        let fixture = try makeFixture()
        let plan = fixture.plan
        let out = fixture.dir.appendingPathComponent("manifest.dng")
        try RotationPanoramaDNG.write(plan: plan, to: out)

        let back = try RotationPanoramaDNG.manifest(from: out)
        XCTAssertNoThrow(try back.validate())
        let expected = RotationPanoramaManifest(plan: plan)
        XCTAssertEqual(back.schema, expected.schema)
        XCTAssertEqual(back.version, expected.version)
        XCTAssertEqual(back.projection, expected.projection)
        XCTAssertEqual(back.canvas, expected.canvas)
        XCTAssertEqual(back.frames, expected.frames)
        XCTAssertEqual(back.maskWidth, expected.maskWidth)
        XCTAssertEqual(back.maskHeight, expected.maskHeight)
        XCTAssertEqual(back.exposureGains, expected.exposureGains)
        XCTAssertEqual(back.weights.count, expected.weights.count)
        var maxWeightDelta = 0.0
        for i in 0..<expected.weights.count {
            let a = [UInt8](back.weights[i])
            let b = [UInt8](expected.weights[i])
            XCTAssertEqual(a.count, b.count)
            for p in 0..<min(a.count, b.count) {
                let delta = abs(Double(a[p]) / 255.0 - Double(b[p]) / 255.0)
                maxWeightDelta = max(maxWeightDelta, delta)
                XCTAssertLessThanOrEqual(delta, 1.0 / 255.0 + 1e-6)
            }
        }
        print("DNG_MANIFEST frames=\(back.frames.count) projection=\(back.projection) maxWeightDelta=\(maxWeightDelta)")

        // 781 writer called without a manifest -> no 700 tag; our reader must throw PanoramaFailure.
        let missing = fixture.dir.appendingPathComponent("no-manifest.dng")
        var pixels = [Float](repeating: 0, count: 64 * 48 * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = 0.2; pixels[i + 1] = 0.3; pixels[i + 2] = 0.4; pixels[i + 3] = 1
        }
        let image = imageFromPixels(pixels, 64, 48)
        try LinearDNGWriter.write(image: image, context: linearContext(), to: missing, manifest: nil)
        XCTAssertThrowsError(try RotationPanoramaDNG.manifest(from: missing)) { error in
            XCTAssertTrue(error is PanoramaFailure, "实际错误：\(error)")
        }
    }

    // MARK: - ④ cancellation / same path / nested output directory

    func testCancellationSamePathAndParentDirectory() throws {
        let fixture = try makeFixture()
        let plan = fixture.plan

        let cancelled = PanoramaCancellation()
        cancelled.cancel()
        let cancelledURL = fixture.dir.appendingPathComponent("cancelled.dng")
        XCTAssertThrowsError(try RotationPanoramaDNG.write(plan: plan, to: cancelledURL,
                                                           cancellation: cancelled)) { error in
            XCTAssertTrue(error is CancellationError, "实际错误：\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledURL.path))

        let input = fixture.urls[0]
        let before = try Data(contentsOf: input)
        XCTAssertThrowsError(try RotationPanoramaDNG.write(plan: plan, to: input)) { error in
            XCTAssertTrue(error is PanoramaFailure, "实际错误：\(error)")
        }
        XCTAssertEqual(try Data(contentsOf: input), before, "同路径错误不得改动输入")

        let nested = fixture.dir.appendingPathComponent("new/parent/dir/out.dng")
        XCTAssertFalse(FileManager.default.fileExists(atPath: nested.deletingLastPathComponent().path))
        try RotationPanoramaDNG.write(plan: plan, to: nested)
        let attributes = try FileManager.default.attributesOfItem(atPath: nested.path)
        XCTAssertGreaterThan((attributes[.size] as? NSNumber)?.intValue ?? 0, 0)
    }

    // MARK: - ⑤ editable hard gate (RAWDecoder + RenderGraph exposure)

    func testEditablePipelineDecodeAndDevelop() throws {
        let fixture = try makeFixture()
        let plan = fixture.plan
        let out = fixture.dir.appendingPathComponent("editable.dng")
        try RotationPanoramaDNG.write(plan: plan, to: out)

        // ⑤a decodeForMeasurement
        let linear: LinearImage
        do {
            linear = try RAWDecoder().decodeForMeasurement(out, scale: 0.5)
        } catch {
            XCTFail("RAWDecoder.decodeForMeasurement 失败：\(error)")
            return
        }
        let expectedW = (Double(plan.canvas.width) * 0.5).rounded()
        let expectedH = (Double(plan.canvas.height) * 0.5).rounded()
        XCTAssertLessThanOrEqual(abs(Double(linear.width) - expectedW), 1.0,
                                 "decode width \(linear.width) expected \(expectedW)")
        XCTAssertLessThanOrEqual(abs(Double(linear.height) - expectedH), 1.0,
                                 "decode height \(linear.height) expected \(expectedH)")

        let composed = try compositePixels(plan)
        let points = coveredPoints(plan, count: 8)
        XCTAssertGreaterThanOrEqual(points.count, 5)
        var maxLinearDelta = 0.0
        for p in points {
            let expected = sampleRGB(composed.rgba, width: composed.width, height: composed.height,
                                     x: p.x, y: p.y)
            let lx = p.x * Double(linear.width) / Double(plan.canvas.width)
            let ly = p.y * Double(linear.height) / Double(plan.canvas.height)
            let actual = sampleRGB(linear.rgba.map { Float($0) }, width: linear.width,
                                   height: linear.height, x: lx + 0.5, y: ly + 0.5)
            for (a, e) in [(actual.0, expected.0), (actual.1, expected.1), (actual.2, expected.2)] {
                let delta = abs(a - e)
                maxLinearDelta = max(maxLinearDelta, delta)
                XCTAssertLessThanOrEqual(delta, 0.06,
                                         "decode 点(\(p.x),\(p.y)) 读回 \(a) 期望 \(e) 差 \(delta)")
            }
        }
        print("DNG_DECODE_MEASUREMENT size=\(linear.width)x\(linear.height) points=\(points.count) maxDelta=\(maxLinearDelta)")

        // ⑤b RenderGraph exposure 0 -> +1 EV (sRGB -> linear ratio ≈ 2)
        let graph = try RenderGraph(input: RenderInput(image: linear, identity: "pano-783"))
        let r0 = try graph.render(EditModel())
        let r1 = try graph.render(EditModel(light: LightGroup(exposure: 1)))
        let d0 = try XCTUnwrap(r0.display)
        let d1 = try XCTUnwrap(r1.display)
        XCTAssertEqual(d0.width, linear.width)
        XCTAssertEqual(d0.height, linear.height)
        XCTAssertEqual(d1.width, linear.width)
        XCTAssertEqual(d1.height, linear.height)

        let centerX = linear.width / 2
        let centerY = linear.height / 2
        var sampled = 0
        var ratios: [Double] = []
        for dy in -1...1 {
            for dx in -1...1 {
                let x = max(0, min(linear.width - 1, centerX + dx * 3))
                let y = max(0, min(linear.height - 1, centerY + dy * 3))
                let idx = (y * linear.width + x) * 4 + 1
                let lin0 = srgbToLinear(Double(d0.rgba[idx]))
                let lin1 = srgbToLinear(Double(d1.rgba[idx]))
                XCTAssertGreaterThan(lin0, 1e-4, "中部像素 \(x),\(y) 太暗")
                let ratio = lin1 / lin0
                ratios.append(ratio)
                XCTAssertTrue(ratio >= 1.7 && ratio <= 2.3,
                              "像素(\(x),\(y)) exposure ratio=\(ratio) lin0=\(lin0) lin1=\(lin1)")
                sampled += 1
            }
        }
        XCTAssertGreaterThanOrEqual(sampled, 9)
        let meanRatio = ratios.reduce(0, +) / Double(ratios.count)
        print("DNG_DEVELOP_EXPOSURE samples=\(sampled) meanRatio=\(meanRatio) min=\(ratios.min() ?? 0) max=\(ratios.max() ?? 0)")
    }

    private func srgbToLinear(_ value: Double) -> Double {
        let c = min(1.0, max(0.0, value))
        if c <= 0.04045 { return c / 12.92 }
        return pow((c + 0.055) / 1.055, 2.4)
    }

    // MARK: - ⑥ no path leakage

    func testManifestHasNoPathLeak() throws {
        let fixture = try makeFixture()
        let out = fixture.dir.appendingPathComponent("leak.dng")
        try RotationPanoramaDNG.write(plan: fixture.plan, to: out)
        let manifest = try RotationPanoramaDNG.manifest(from: out)
        let data = try manifest.encoded()
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains("\"/Users/\""))
        XCTAssertFalse(json.contains("/Users/"))
        for source in fixture.plan.sources {
            XCTAssertFalse(json.contains(source.url.deletingLastPathComponent().path))
        }
        for frame in manifest.frames {
            XCTAssertFalse(frame.filename.contains("/"), "filename 含路径：\(frame.filename)")
            XCTAssertEqual(frame.filename, (frame.filename as NSString).lastPathComponent)
        }
    }

    // MARK: - ⑫ ⑬ explicit label and unmarked single-frame

    func testPanoramaLabelAndSingleFrameUnmarked() throws {
        let fixture = try makeFixture()
        let out = fixture.dir.appendingPathComponent("marked.dng")
        try RotationPanoramaDNG.write(plan: fixture.plan, to: out)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        XCTAssertEqual(imageTypeLabel(source), "Panorama")
        let comment = trimmedComment(userComment(source))
        XCTAssertTrue(comment.components(separatedBy: .newlines).contains("Photons Panorama"),
                      "UserComment=\(comment)")
        let rawMetadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil)
        XCTAssertTrue(PhotonsPanoramaLabel.isMarked(rawMetadata))
        // Marked DNG still decodes (Exif IFD did not break offsets).
        let decoded = try decodeLinearDNG(out)
        XCTAssertEqual(decoded.width, fixture.plan.canvas.width)
        XCTAssertEqual(decoded.height, fixture.plan.canvas.height)
        let center = sampleRGB(decoded.rgba, width: decoded.width, height: decoded.height,
                               x: Double(decoded.width) / 2.0, y: Double(decoded.height) / 2.0)
        XCTAssertGreaterThan(center.0 + center.1 + center.2, 0.02, "marked DNG 中心不应全黑")

        // 781 writer without markPanorama: no label anywhere.
        let plain = fixture.dir.appendingPathComponent("plain.dng")
        var pixels = [Float](repeating: 0, count: 48 * 32 * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = 0.3; pixels[i + 1] = 0.4; pixels[i + 2] = 0.5; pixels[i + 3] = 1
        }
        try LinearDNGWriter.write(image: imageFromPixels(pixels, 48, 32),
                                  context: linearContext(), to: plain, manifest: nil)
        let plainSource = try XCTUnwrap(CGImageSourceCreateWithURL(plain as CFURL, nil))
        XCTAssertNil(imageTypeLabel(plainSource))
        XCTAssertFalse(trimmedComment(userComment(plainSource)).contains("Photons Panorama"))

        // Single-frame RotationPanoramaDNG.write: manifest stays, label does not.
        let single = try makeFixture(frames: 1, outputScale: 0.25)
        let singleOut = single.dir.appendingPathComponent("single.dng")
        try RotationPanoramaDNG.write(plan: single.plan, to: singleOut)
        let singleSource = try XCTUnwrap(CGImageSourceCreateWithURL(singleOut as CFURL, nil))
        XCTAssertNil(imageTypeLabel(singleSource))
        XCTAssertFalse(trimmedComment(userComment(singleSource)).contains("Photons Panorama"))
        let singleManifest = try RotationPanoramaDNG.manifest(from: singleOut)
        XCTAssertEqual(singleManifest.frames.count, 1)
        XCTAssertEqual(singleManifest.projection, single.plan.canvas.projection.rawValue)
    }
}
