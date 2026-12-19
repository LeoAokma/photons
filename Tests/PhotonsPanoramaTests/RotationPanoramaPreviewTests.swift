import XCTest
import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import PhotonsPanorama

final class RotationPanoramaPreviewTests: XCTestCase {

    private static let world = RotationPanoramaTestSupport.World(seed: 791)
    private static let wideDims: [(yaw: Double, pitch: Double, roll: Double)] = [
        (0, 0, 0), (22, 0, 0), (44, 0, 0)
    ]
    private static let skewedDims: [(yaw: Double, pitch: Double, roll: Double)] = [
        (0, 0, 8), (28, 0, -8), (56, 0, 8)
    ]

    // MARK: - fixtures / helpers

    private func makeFixture(name: String, width: Int = 640, height: Int = 480,
                             dims: [(yaw: Double, pitch: Double, roll: Double)],
                             hfov: Double = 65) throws -> (dir: URL, urls: [URL]) {
        let dir = RotationPanoramaTestSupport.tempDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        var urls: [URL] = []
        for (i, d) in dims.enumerated() {
            let url = dir.appendingPathComponent("\(name)-\(i).png")
            try RotationPanoramaTestSupport.renderSource(
                world: Self.world, width: width, height: height,
                yaw: d.yaw, pitch: d.pitch, roll: d.roll, hfov: hfov, to: url)
            urls.append(url)
        }
        return (dir, urls)
    }

    private func makeSession(urls: [URL], previewLongSide: Int = 640,
                             previewMaxLongSide: Int = 1024,
                             hfov: Double = 65,
                             refineFocal: Bool = true) throws -> RotationPanoramaPreviewSession {
        var options = RotationPanoramaOptions()
        options.assumedHFOVDegrees = hfov
        options.workLongSide = 1600
        options.refineFocal = refineFocal
        return try RotationPanoramaPreviewSession(
            urls: urls, options: options,
            previewLongSide: previewLongSide, previewMaxLongSide: previewMaxLongSide)
    }

    private func rgbaPixels(of image: CGImage) -> (width: Int, height: Int, rgba: [UInt8]) {
        let w = image.width
        let h = image.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        rgba.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let context = CGContext(data: base, width: w, height: h,
                                          bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return
            }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (w, h, rgba)
    }

    private func minCornerAlpha(_ image: CGImage) -> Double {
        let (w, h, rgba) = rgbaPixels(of: image)
        let corners = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
        return corners.map { Double(rgba[($0.1 * w + $0.0) * 4 + 3]) / 255.0 }.min() ?? 1
    }

    private func assertOpaqueEdges(_ image: CGImage, _ label: String,
                                   stride step: Int = 4,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let (w, h, rgba) = rgbaPixels(of: image)
        var minAlpha = 1.0
        func check(_ x: Int, _ y: Int) {
            let a = Double(rgba[(y * w + x) * 4 + 3]) / 255.0
            if a < minAlpha { minAlpha = a }
        }
        for x in stride(from: 0, to: w, by: step) {
            check(x, 0)
            check(x, h - 1)
        }
        for y in stride(from: 0, to: h, by: step) {
            check(0, y)
            check(w - 1, y)
        }
        check(0, 0); check(w - 1, 0); check(0, h - 1); check(w - 1, h - 1)
        XCTAssertGreaterThanOrEqual(minAlpha, 0.94,
                                    "\(label) 裁切后四边 alpha 不足：\(minAlpha)",
                                    file: file, line: line)
    }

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
            throw PanoramaFailure("CIRAWFilter 无输出")
        }
        let extent = output.extent
        let w = Int(extent.width.rounded())
        let h = Int(extent.height.rounded())
        let translated = extent.origin == .zero ? output
            : output.transformed(by: CGAffineTransform(translationX: -extent.origin.x,
                                                        y: -extent.origin.y))
        return (w, h, RotationPanoramaTestSupport.renderLinear(image: translated,
                                                               width: w, height: h))
    }

    private func mean3x3(_ rgba: [Float], width: Int, height: Int,
                         x: Int, y: Int) -> (Double, Double, Double) {
        var r = 0.0, g = 0.0, b = 0.0
        var count = 0.0
        for dy in -1...1 {
            for dx in -1...1 {
                let px = min(width - 1, max(0, x + dx))
                let py = min(height - 1, max(0, y + dy))
                let i = (py * width + px) * 4
                r += Double(rgba[i])
                g += Double(rgba[i + 1])
                b += Double(rgba[i + 2])
                count += 1
            }
        }
        return (r / count, g / count, b / count)
    }

    private func dngPixelSize(_ url: URL) throws -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            throw PanoramaFailure("无法读取 DNG 尺寸")
        }
        return (w, h)
    }

    // ④ init 计数与默认投影
    func testInitCountsAndDefaultProjection() throws {
        let fixture = try makeFixture(name: "init", dims: Self.wideDims)
        var options = RotationPanoramaOptions()
        options.assumedHFOVDegrees = 65
        options.workLongSide = 1600
        let session = try RotationPanoramaPreviewSession(
            urls: fixture.urls, options: options, previewLongSide: 640)
        XCTAssertEqual(session.decodeCount, 3)
        XCTAssertEqual(session.registrationCount, 1)
        XCTAssertEqual(session.compositeBuildCount, 0)
        XCTAssertGreaterThanOrEqual(session.residualPixels, 0)
        // 3 帧 640×480 hfov 65 yaw 0/22/44：spherical 拟合 vfov < 100°、hfov ≥ 100°
        // → 默认 .cylindrical（同时透视画布仍可覆盖，便于三投影测试）。
        XCTAssertEqual(session.defaultProjection, .cylindrical)
    }

    // ⑤ 三投影 render + 缓存命中计数
    func testThreeProjectionsRenderAndCacheCounts() throws {
        let fixture = try makeFixture(name: "cache", dims: Self.wideDims)
        let initStart = Date()
        let session = try makeSession(urls: fixture.urls)
        let initMs = Date().timeIntervalSince(initStart) * 1000
        print(String(format: "TIMING initMs=%.1f", initMs))
        var sizes: [RotationPanoramaProjection: (Int, Int)] = [:]
        for projection in RotationPanoramaProjection.allCases {
            let firstStart = Date()
            let p = try session.render(projection: projection, autoCrop: false)
            let firstMs = Date().timeIntervalSince(firstStart) * 1000
            print(String(format: "TIMING firstRender %@ ms=%.1f", projection.rawValue, firstMs))
            XCTAssertEqual(p.image.width, p.width)
            XCTAssertEqual(p.image.height, p.height)
            XCTAssertLessThanOrEqual(max(p.width, p.height), 1024,
                                     "\(projection) 预览长边应 ≤ 1024，实际 \(p.width)x\(p.height)")
            XCTAssertGreaterThan(p.outputWidth, 0)
            XCTAssertGreaterThan(p.outputHeight, 0)
            XCTAssertFalse(p.autoCropped)
            XCTAssertEqual(p.projection, projection)
            XCTAssertEqual(p.frameCount, 3)
            XCTAssertEqual(p.residualPixels, session.residualPixels)
            sizes[projection] = (p.width, p.height)
        }
        XCTAssertEqual(session.decodeCount, 3)
        XCTAssertEqual(session.registrationCount, 1)
        XCTAssertEqual(session.compositeBuildCount, 3)

        let hitStart = Date()
        for projection in RotationPanoramaProjection.allCases {
            let again = try session.render(projection: projection, autoCrop: false)
            XCTAssertEqual(again.width, sizes[projection]?.0)
            XCTAssertEqual(again.height, sizes[projection]?.1)
            let cropStart = Date()
            _ = try session.render(projection: projection, autoCrop: true)
            print(String(format: "TIMING cropToggle %@ ms=%.1f",
                         projection.rawValue, Date().timeIntervalSince(cropStart) * 1000))
        }
        print(String(format: "TIMING cacheHitAll3Ms=%.1f",
                     Date().timeIntervalSince(hitStart) * 1000))
        XCTAssertEqual(session.decodeCount, 3)
        XCTAssertEqual(session.registrationCount, 1)
        XCTAssertEqual(session.compositeBuildCount, 3)
    }

    // ⑥ init 之后源文件移动/删除仍可渲染
    func testRenderWithoutReadingDiskAfterInit() throws {
        let fixture = try makeFixture(name: "nodisk", dims: Self.wideDims)
        let session = try makeSession(urls: fixture.urls)
        XCTAssertEqual(session.decodeCount, 3)
        XCTAssertEqual(session.registrationCount, 1)
        let movedDir = fixture.dir.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.createDirectory(at: movedDir, withIntermediateDirectories: true)
        for url in fixture.urls {
            try FileManager.default.moveItem(at: url,
                                             to: movedDir.appendingPathComponent(url.lastPathComponent))
        }
        let p = try session.render(projection: .perspective, autoCrop: false)
        XCTAssertGreaterThan(p.width, 0)
        XCTAssertEqual(session.decodeCount, 3)
        XCTAssertEqual(session.registrationCount, 1)
        XCTAssertEqual(session.compositeBuildCount, 1)
        let p2 = try session.render(projection: .perspective, autoCrop: true)
        XCTAssertGreaterThan(p2.width, 0)
        let p3 = try session.render(projection: .perspective, autoCrop: false)
        XCTAssertEqual(p3.width, p.width)
        XCTAssertEqual(session.decodeCount, 3)
        XCTAssertEqual(session.registrationCount, 1)
        XCTAssertEqual(session.compositeBuildCount, 1)
    }

    // ⑦ 自动裁切预览（无黑边）+ 缓存计数不变
    func testAutoCropPreviewEdgesAndNoRebuild() throws {
        let fixture = try makeFixture(name: "autocrop", dims: Self.skewedDims)
        let session = try makeSession(urls: fixture.urls, refineFocal: false)
        var expectedBuilds = 0
        for projection in [RotationPanoramaProjection.cylindrical, .spherical] {
            let full = try session.render(projection: projection, autoCrop: false)
            expectedBuilds += 1
            XCTAssertEqual(session.compositeBuildCount, expectedBuilds)
            XCTAssertFalse(full.autoCropped)
            XCTAssertLessThan(minCornerAlpha(full.image), 0.1,
                              "\(projection) 未裁切预览应至少有一角透明/未覆盖")
            let cropped = try session.render(projection: projection, autoCrop: true)
            XCTAssertEqual(session.compositeBuildCount, expectedBuilds)
            XCTAssertEqual(session.decodeCount, 3)
            XCTAssertEqual(session.registrationCount, 1)
            XCTAssertTrue(cropped.autoCropped, "\(projection) 应实际应用裁切")
            let crop = try XCTUnwrap(cropped.cropFraction, "\(projection) cropFraction")
            XCTAssertGreaterThan(crop.width, 0)
            XCTAssertGreaterThan(crop.height, 0)
            XCTAssertLessThanOrEqual(crop.x + crop.width, 1.000001)
            XCTAssertLessThanOrEqual(crop.y + crop.height, 1.000001)
            XCTAssertLessThan(cropped.width, full.width)
            XCTAssertLessThan(cropped.height, full.height)
            assertOpaqueEdges(cropped.image, projection.rawValue)
            let again = try session.render(projection: projection, autoCrop: true)
            XCTAssertEqual(again.width, cropped.width)
            XCTAssertEqual(again.height, cropped.height)
            XCTAssertEqual(session.compositeBuildCount, expectedBuilds)
            print("AUTOCROP \(projection) full=\(full.width)x\(full.height) crop=\(cropped.width)x\(cropped.height) fraction=\(crop)")
        }
        XCTAssertEqual(session.decodeCount, 3)
        XCTAssertEqual(session.registrationCount, 1)
        XCTAssertEqual(session.compositeBuildCount, 2)
    }

    // ⑧ 输出尺寸与视角
    func testAutoCropOutputDimensionsAndFOV() throws {
        let fixture = try makeFixture(name: "fov", dims: Self.skewedDims)
        let session = try makeSession(urls: fixture.urls, refineFocal: false)
        let projection = RotationPanoramaProjection.spherical
        let full = try session.render(projection: projection, autoCrop: false)
        let cropped = try session.render(projection: projection, autoCrop: true)
        let crop = try XCTUnwrap(cropped.cropFraction)
        let expectedOutput = try XCTUnwrap(RotationPanoramaAutoCrop.pixelRect(
            crop, canvasWidth: full.outputWidth, canvasHeight: full.outputHeight))
        XCTAssertEqual(cropped.outputWidth, Int(expectedOutput.width))
        XCTAssertEqual(cropped.outputHeight, Int(expectedOutput.height))
        let expectedPreview = try XCTUnwrap(RotationPanoramaAutoCrop.pixelRect(
            crop, canvasWidth: full.width, canvasHeight: full.height))
        XCTAssertEqual(cropped.width, Int(expectedPreview.width))
        XCTAssertEqual(cropped.height, Int(expectedPreview.height))
        XCTAssertGreaterThanOrEqual(full.outputWidth, cropped.outputWidth)
        XCTAssertGreaterThanOrEqual(full.outputHeight, cropped.outputHeight)
        XCTAssertGreaterThan(cropped.hfovDegrees, 0)
        XCTAssertGreaterThan(cropped.vfovDegrees, 0)
        XCTAssertLessThanOrEqual(cropped.hfovDegrees, 360)
        XCTAssertLessThanOrEqual(cropped.vfovDegrees, 180)
        XCTAssertLessThan(cropped.hfovDegrees, full.hfovDegrees)
        XCTAssertLessThan(cropped.vfovDegrees, full.vfovDegrees)
        XCTAssertFalse(full.autoCropped)
        print("AUTOCROP_FOV fullHfov=\(full.hfovDegrees) cropHfov=\(cropped.hfovDegrees) fullOutput=\(full.outputWidth)x\(full.outputHeight) cropOutput=\(cropped.outputWidth)x\(cropped.outputHeight)")
    }

    // ⑨ compose 裁切 DNG + ⑪ 预览≈全分辨率一致性
    func testComposeAutoCropDNGAndPreviewConsistency() throws {
        let fixture = try makeFixture(name: "dng", dims: Self.skewedDims)
        let session = try makeSession(urls: fixture.urls, refineFocal: false)
        let projection = RotationPanoramaProjection.cylindrical
        let preview = try session.render(projection: projection, autoCrop: false)

        let croppedURL = fixture.dir.appendingPathComponent("cropped.dng")
        let croppedResult = try session.compose(to: croppedURL, projection: projection,
                                                autoCrop: true)
        XCTAssertEqual(croppedResult.projection, projection)
        XCTAssertTrue(croppedResult.autoCropped)
        let croppedSize = try dngPixelSize(croppedURL)
        XCTAssertEqual(croppedResult.width, croppedSize.width)
        XCTAssertEqual(croppedResult.height, croppedSize.height)
        let croppedManifest = try RotationPanoramaDNG.manifest(from: croppedURL)
        XCTAssertEqual(croppedManifest.projection, projection.rawValue)
        XCTAssertNotNil(croppedManifest.crop)
        XCTAssertNoThrow(try croppedManifest.validate())
        let decodedCrop = try decodeLinearDNG(croppedURL)
        XCTAssertEqual(decodedCrop.width, croppedResult.width)
        XCTAssertEqual(decodedCrop.height, croppedResult.height)
        let cw = decodedCrop.width, ch = decodedCrop.height
        let croppedProbes: [(String, Int, Int)] = [
            ("TL", 0, 0), ("TR", cw - 1, 0), ("BL", 0, ch - 1), ("BR", cw - 1, ch - 1),
            ("T", cw / 2, 0), ("B", cw / 2, ch - 1),
            ("L", 0, ch / 2), ("R", cw - 1, ch / 2)
        ]
        var minProbe = Double.greatestFiniteMagnitude
        for (name, x, y) in croppedProbes {
            let (r, g, b) = mean3x3(decodedCrop.rgba, width: cw, height: ch, x: x, y: y)
            let avg = (r + g + b) / 3.0
            minProbe = min(minProbe, avg)
            XCTAssertGreaterThan(avg, 0.005,
                                 "裁切 DNG \(name) 邻域 \(r),\(g),\(b) 太暗（黑边）")
        }
        print("DNG_CROP size=\(croppedResult.width)x\(croppedResult.height) minEdgeAvg=\(minProbe)")

        let fullURL = fixture.dir.appendingPathComponent("full.dng")
        let fullResult = try session.compose(to: fullURL, projection: projection,
                                             autoCrop: false)
        XCTAssertEqual(fullResult.projection, projection)
        XCTAssertFalse(fullResult.autoCropped)
        let fullManifest = try RotationPanoramaDNG.manifest(from: fullURL)
        XCTAssertNil(fullManifest.crop)
        let fullSize = try dngPixelSize(fullURL)
        XCTAssertEqual(fullResult.width, fullSize.width)
        XCTAssertEqual(fullResult.height, fullSize.height)
        XCTAssertGreaterThan(fullResult.width, croppedResult.width)
        XCTAssertGreaterThan(fullResult.height, croppedResult.height)
        let decodedFull = try decodeLinearDNG(fullURL)
        XCTAssertEqual(decodedFull.width, fullResult.width)
        XCTAssertEqual(decodedFull.height, fullResult.height)
        let fw = decodedFull.width, fh = decodedFull.height
        let fullCorners = [(0, 0), (fw - 1, 0), (0, fh - 1), (fw - 1, fh - 1)]
        var darkCorners = 0
        var cornerValues: [Double] = []
        for (x, y) in fullCorners {
            let (r, g, b) = mean3x3(decodedFull.rgba, width: fw, height: fh, x: x, y: y)
            let avg = (r + g + b) / 3.0
            cornerValues.append(avg)
            if avg < 0.005 { darkCorners += 1 }
        }
        XCTAssertGreaterThanOrEqual(darkCorners, 1,
                                    "未裁切 DNG 至少一个角应为黑边：\(cornerValues)")
        print("DNG_FULL size=\(fullResult.width)x\(fullResult.height) cornerAvgs=\(cornerValues)")

        // ⑪ 预览≈全分辨率
        let manifestHfov = fullManifest.canvas.hfovDegrees
        let hfovRel = abs(preview.hfovDegrees - manifestHfov) / manifestHfov
        XCTAssertLessThanOrEqual(hfovRel, 0.03,
                                 "预览 hfov=\(preview.hfovDegrees) 全分辨率 hfov=\(manifestHfov)")
        let previewAspect = Double(preview.width) / Double(preview.height)
        let outputAspect = Double(preview.outputWidth) / Double(preview.outputHeight)
        let aspectRel = abs(previewAspect - outputAspect) / outputAspect
        XCTAssertLessThanOrEqual(aspectRel, 0.02,
                                 "预览比例=\(previewAspect) 输出比例=\(outputAspect)")
        print("PREVIEW_FULL previewHfov=\(preview.hfovDegrees) manifestHfov=\(manifestHfov) aspectRel=\(aspectRel)")
    }

    // ⑩ 取消 / 进度
    func testCancellationAndProgress() throws {
        let fixture = try makeFixture(name: "cancel", dims: Self.wideDims)
        var options = RotationPanoramaOptions()
        options.assumedHFOVDegrees = 65
        options.workLongSide = 1600
        let cancelled = PanoramaCancellation()
        cancelled.cancel()
        XCTAssertThrowsError(try RotationPanoramaPreviewSession(
            urls: fixture.urls, options: options, cancellation: cancelled)) { error in
            XCTAssertTrue(error is CancellationError, "init 应抛 CancellationError：\(error)")
        }

        var initMessages: [String] = []
        let session = try RotationPanoramaPreviewSession(
            urls: fixture.urls, options: options, previewLongSide: 640,
            cancellation: PanoramaCancellation()) { message in
                initMessages.append(message)
            }
        XCTAssertTrue(initMessages.contains(where: { !$0.isEmpty }),
                      "init progress 至少一条非空文本")

        XCTAssertThrowsError(try session.render(projection: .cylindrical, autoCrop: false,
                                                cancellation: cancelled)) { error in
            XCTAssertTrue(error is CancellationError, "render 应抛 CancellationError：\(error)")
        }
        let target = fixture.dir.appendingPathComponent("cancelled-compose.dng")
        XCTAssertThrowsError(try session.compose(to: target, projection: .cylindrical,
                                                 autoCrop: true, cancellation: cancelled)) { error in
            XCTAssertTrue(error is CancellationError, "compose 应抛 CancellationError：\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path),
                       "取消的 compose 不应留下目标文件")

        var renderMessages: [String] = []
        let preview = try session.render(projection: .cylindrical, autoCrop: false) { message in
            renderMessages.append(message)
        }
        XCTAssertGreaterThan(preview.width, 0)
        XCTAssertTrue(renderMessages.contains(where: { !$0.isEmpty }),
                      "render progress 至少一条非空文本")
        XCTAssertEqual(session.decodeCount, 3)
        XCTAssertEqual(session.registrationCount, 1)

        // 帧数校验
        XCTAssertThrowsError(try RotationPanoramaPreviewSession(urls: [fixture.urls[0]])) { error in
            XCTAssertTrue(error is PanoramaFailure)
        }
        var limited = options
        limited.maxFrames = 2
        XCTAssertThrowsError(try RotationPanoramaPreviewSession(urls: fixture.urls,
                                                                options: limited)) { error in
            XCTAssertTrue(error is PanoramaFailure)
        }
    }
}
