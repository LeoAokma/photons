import XCTest
import Foundation
import CoreGraphics
import CoreImage
import PhotonsPanorama

final class RotationPanoramaAutoCropTests: XCTestCase {

    private func maskData(_ values: [Float]) -> Data {
        values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private func makeMask(width: Int, height: Int,
                          frames: Int = 1,
                          covered: (Int, Int) -> Bool) -> [Data] {
        var result: [Data] = []
        for frame in 0..<frames {
            var values = [Float](repeating: 0, count: width * height)
            let value: Float = frames == 1 ? 1.0 : (frame == 0 ? 0.5 : 0.5)
            for y in 0..<height {
                for x in 0..<width where covered(x, y) {
                    values[y * width + x] = value
                }
            }
            result.append(maskData(values))
        }
        return result
    }

    // ① 最大矩形算法：L 形内缩 + 多帧求和 + 非凸 U 形 + 输入校验
    func testMaxRectangleLShapeErosionAndTies() throws {
        let width = 24, height = 12
        let lShape = makeMask(width: width, height: height) { x, y in
            let body = x >= 4 && x <= 19 && y >= 2 && y <= 9
            let stem = x >= 4 && x <= 7 && y >= 0 && y <= 11
            return body || stem
        }
        let crop = try XCTUnwrap(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: width, maskHeight: height, blendMasks: lShape))
        // margin = max(1, round(0.005 * 24)) = 1；内缩后最大矩形 x=5...18, y=3...8（14×6）。
        XCTAssertEqual(crop.x, 5.0 / 24.0, accuracy: 1e-12)
        XCTAssertEqual(crop.y, 3.0 / 12.0, accuracy: 1e-12)
        XCTAssertEqual(crop.width, 14.0 / 24.0, accuracy: 1e-12)
        XCTAssertEqual(crop.height, 6.0 / 12.0, accuracy: 1e-12)

        // 两帧各 0.5 叠加 → sumW = 1.0，覆盖判定一致。
        let split = makeMask(width: width, height: height, frames: 2) { x, y in
            let body = x >= 4 && x <= 19 && y >= 2 && y <= 9
            let stem = x >= 4 && x <= 7 && y >= 0 && y <= 11
            return body || stem
        }
        let splitCrop = try XCTUnwrap(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: width, maskHeight: height, blendMasks: split))
        XCTAssertEqual(splitCrop, crop)

        // 覆盖不足 0.999（两帧各 0.49）→ 全部未覆盖。
        var weak = [Float](repeating: 0, count: width * height)
        for i in 0..<weak.count { weak[i] = 0.49 }
        let weakData = maskData(weak)
        XCTAssertNil(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: width, maskHeight: height, blendMasks: [weakData, weakData]))

        // 非凸 U 形：空洞不能被矩形跨过。
        let uWidth = 20, uHeight = 12
        let uShape = makeMask(width: uWidth, height: uHeight) { x, y in
            let leftArm = x >= 2 && x <= 6 && y >= 2 && y <= 11
            let rightArm = x >= 13 && x <= 17 && y >= 2 && y <= 11
            let bottom = x >= 2 && x <= 17 && y >= 8 && y <= 11
            return leftArm || rightArm || bottom
        }
        let uCrop = try XCTUnwrap(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: uWidth, maskHeight: uHeight, blendMasks: uShape))
        // 内缩后底部横条 y=9...10, x=3...16（14×2，面积 28 最大），不触及 y<=7 的空洞。
        XCTAssertEqual(uCrop.x, 3.0 / 20.0, accuracy: 1e-12)
        XCTAssertEqual(uCrop.y, 9.0 / 12.0, accuracy: 1e-12)
        XCTAssertEqual(uCrop.width, 14.0 / 20.0, accuracy: 1e-12)
        XCTAssertEqual(uCrop.height, 2.0 / 12.0, accuracy: 1e-12)
        let rect = try XCTUnwrap(RotationPanoramaAutoCrop.pixelRect(
            uCrop, canvasWidth: uWidth, canvasHeight: uHeight))
        XCTAssertFalse(rect.intersects(CGRect(x: 7, y: 2, width: 6, height: 6)),
                       "矩形不得覆盖 U 形空洞")
        // 面积阈值：28 / 240 ≈ 0.117 < 0.5 → nil。
        XCTAssertNil(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: uWidth, maskHeight: uHeight, blendMasks: uShape,
            minimumAreaFraction: 0.5))

        // 并列规则：同面积/同宽/同 y → x 小者胜。
        let tieWidth = 20, tieHeight = 8
        let tieMask = makeMask(width: tieWidth, height: tieHeight) { x, y in
            let first = x >= 2 && x <= 5 && y >= 2 && y <= 5
            let second = x >= 12 && x <= 15 && y >= 2 && y <= 5
            return first || second
        }
        let tieCrop = try XCTUnwrap(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: tieWidth, maskHeight: tieHeight, blendMasks: tieMask,
            minimumAreaFraction: 0.01))
        XCTAssertEqual(tieCrop.x, 3.0 / 20.0, accuracy: 1e-12)
        XCTAssertEqual(tieCrop.y, 3.0 / 8.0, accuracy: 1e-12)
        XCTAssertEqual(tieCrop.width, 2.0 / 20.0, accuracy: 1e-12)
        XCTAssertEqual(tieCrop.height, 2.0 / 8.0, accuracy: 1e-12)

        // 非法输入 fail closed。
        XCTAssertNil(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: 0, maskHeight: height, blendMasks: lShape))
        XCTAssertNil(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: width, maskHeight: 0, blendMasks: lShape))
        XCTAssertNil(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: width, maskHeight: height, blendMasks: []))
        XCTAssertNil(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: width, maskHeight: height, blendMasks: [Data(count: 7)]))
        let empty = makeMask(width: width, height: height) { _, _ in false }
        XCTAssertNil(RotationPanoramaAutoCrop.cropFraction(
            maskWidth: width, maskHeight: height, blendMasks: empty))
    }

    // ② pixelRect + CIImage 裁切方向与校验
    func testPixelRectAndCroppedImageDirection() throws {
        let crop = RotationPanoramaCrop(x: 0.25, y: 0.1, width: 0.5, height: 0.5)
        let rect = try XCTUnwrap(RotationPanoramaAutoCrop.pixelRect(
            crop, canvasWidth: 400, canvasHeight: 200))
        XCTAssertEqual(rect, CGRect(x: 100, y: 20, width: 200, height: 100))

        let clampCrop = RotationPanoramaCrop(x: -0.1, y: -0.1, width: 1.5, height: 1.5)
        XCTAssertEqual(RotationPanoramaAutoCrop.pixelRect(
            clampCrop, canvasWidth: 400, canvasHeight: 200),
            CGRect(x: 0, y: 0, width: 400, height: 200))
        XCTAssertNil(RotationPanoramaAutoCrop.pixelRect(
            RotationPanoramaCrop(x: 0.5, y: 0.5, width: 0, height: 0.5),
            canvasWidth: 400, canvasHeight: 200))
        XCTAssertNil(RotationPanoramaAutoCrop.pixelRect(
            RotationPanoramaCrop(x: 0.5, y: 0.5, width: -0.2, height: 0.5),
            canvasWidth: 400, canvasHeight: 200))
        XCTAssertNil(RotationPanoramaAutoCrop.pixelRect(
            RotationPanoramaCrop(x: 1.1, y: 0.1, width: 0.2, height: 0.2),
            canvasWidth: 400, canvasHeight: 200))
        XCTAssertNil(RotationPanoramaAutoCrop.pixelRect(
            crop, canvasWidth: 0, canvasHeight: 200))

        // 顶行 0.1 / 底行 0.9 的线性测试图。
        let width = 32, height = 32
        var pixels = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let v: Float = y < height / 2 ? 0.1 : 0.9
            for x in 0..<width {
                let i = (y * width + x) * 4
                pixels[i] = v
                pixels[i + 1] = v
                pixels[i + 2] = v
                pixels[i + 3] = 1
            }
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        let image = CIImage(bitmapData: data, bytesPerRow: width * 16,
                            size: CGSize(width: width, height: height),
                            format: .RGBAf, colorSpace: RotationPanoramaEngine.linearSpace)
        let originalPixels = RotationPanoramaTestSupport.renderLinear(
            image: image, width: width, height: height)
        XCTAssertEqual(Double(originalPixels[(0 * width + width / 2) * 4]), 0.1, accuracy: 0.01)
        XCTAssertEqual(Double(originalPixels[((height - 1) * width + width / 2) * 4]), 0.9,
                       accuracy: 0.01)

        let topHalf = try RotationPanoramaAutoCrop.croppedImage(
            image, toTopLeftRect: CGRect(x: 0, y: 0, width: width, height: height / 2))
        XCTAssertEqual(topHalf.extent.origin.x, 0, accuracy: 1e-9)
        XCTAssertEqual(topHalf.extent.origin.y, 0, accuracy: 1e-9)
        XCTAssertEqual(topHalf.extent.width, CGFloat(width), accuracy: 1e-9)
        XCTAssertEqual(topHalf.extent.height, CGFloat(height / 2), accuracy: 1e-9)
        let topPixels = RotationPanoramaTestSupport.renderLinear(
            image: topHalf, width: width, height: height / 2)
        let topRow = Double(topPixels[(0 * width + width / 2) * 4])
        let bottomRow = Double(topPixels[((height / 2 - 1) * width + width / 2) * 4])
        XCTAssertEqual(topRow, 0.1, accuracy: 0.01, "裁切后顶行应为 0.1")
        XCTAssertEqual(bottomRow, 0.1, accuracy: 0.01, "裁切后底行仍应为上半的 0.1")

        let bottomHalf = try RotationPanoramaAutoCrop.croppedImage(
            image, toTopLeftRect: CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        let bottomPixels = RotationPanoramaTestSupport.renderLinear(
            image: bottomHalf, width: width, height: height / 2)
        XCTAssertEqual(Double(bottomPixels[(0 * width + width / 2) * 4]), 0.9, accuracy: 0.01)
        XCTAssertEqual(Double(bottomPixels[((height / 2 - 1) * width + width / 2) * 4]), 0.9,
                       accuracy: 0.01)

        // extent 原点非零：先平移回原点再裁。
        let translated = image.transformed(by: CGAffineTransform(translationX: 7, y: 11))
        let normalizedCrop = try RotationPanoramaAutoCrop.croppedImage(
            translated, toTopLeftRect: CGRect(x: 0, y: 0, width: width, height: height / 2))
        XCTAssertEqual(normalizedCrop.extent.origin.x, 0, accuracy: 1e-9)
        XCTAssertEqual(normalizedCrop.extent.origin.y, 0, accuracy: 1e-9)
        let normalizedPixels = RotationPanoramaTestSupport.renderLinear(
            image: normalizedCrop, width: width, height: height / 2)
        XCTAssertEqual(Double(normalizedPixels[((height / 2 - 1) * width + width / 2) * 4]),
                       0.1, accuracy: 0.01)

        func expectFailure(_ rect: CGRect, _ label: String) {
            XCTAssertThrowsError(
                try RotationPanoramaAutoCrop.croppedImage(image, toTopLeftRect: rect),
                label) { error in
                XCTAssertTrue(error is PanoramaFailure, "\(label) 实际：\(error)")
            }
        }
        expectFailure(CGRect(x: -1, y: 0, width: 8, height: 8), "负 x")
        expectFailure(CGRect(x: 0, y: 0, width: 33, height: 8), "超右")
        expectFailure(CGRect(x: 0, y: 0, width: 8, height: 33), "超下")
        expectFailure(CGRect(x: 0.5, y: 0, width: 8, height: 8), "非整数")
        expectFailure(CGRect(x: 0, y: 0, width: 0, height: 8), "空宽")
        expectFailure(CGRect(x: 0, y: 0, width: 8, height: 0), "空高")
        expectFailure(CGRect(x: 0, y: 0, width: Double.nan, height: 8), "NaN")
    }

    // ③ Manifest 可选 crop：往返、旧 JSON 兼容、validate 拒绝用例
    func testManifestCropRoundTripLegacyAndValidation() throws {
        let legacyJSON = """
        {
          "schema": "photons.panorama.rotation",
          "version": 1,
          "projection": "perspective",
          "canvas": {"width": 16, "height": 12, "focalPixels": 10, "originX": 8,
                     "originY": 6, "hfovDegrees": 77.3, "vfovDegrees": 61.9,
                     "outputScale": 1},
          "frames": [{"filename": "a.png", "width": 16, "height": 12,
                      "hfovDegrees": 77.3, "focalPixels": 10,
                      "rotation": [1, 0, 0, 0, 1, 0, 0, 0, 1],
                      "yawDegrees": 0, "pitchDegrees": 0, "rollDegrees": 0}],
          "maskWidth": 2,
          "maskHeight": 2,
          "weights": ["AAAAAA=="],
          "exposureGains": [1]
        }
        """
        let legacyData = Data(legacyJSON.utf8)
        let legacy = try RotationPanoramaManifest.decoded(from: legacyData)
        XCTAssertNil(legacy.crop)
        XCTAssertNoThrow(try legacy.validate())
        let legacyEncoded = try legacy.encoded()
        XCTAssertFalse(String(decoding: legacyEncoded, as: UTF8.self).contains("\"crop\""),
                       "crop == nil 时编码不得出现 crop 键")

        var withCrop = legacy
        withCrop.crop = RotationPanoramaManifest.Crop(x: 0.125, y: 0.25, width: 0.5, height: 0.5)
        XCTAssertNoThrow(try withCrop.validate())
        let encoded = try withCrop.encoded()
        let encodedText = String(decoding: encoded, as: UTF8.self)
        XCTAssertTrue(encodedText.contains("\"crop\""))
        let decoded = try RotationPanoramaManifest.decoded(from: encoded)
        XCTAssertEqual(decoded.crop, withCrop.crop)
        XCTAssertEqual(decoded, withCrop)
        XCTAssertNoThrow(try decoded.validate())

        var fullCrop = withCrop
        fullCrop.crop = RotationPanoramaManifest.Crop(x: 0, y: 0, width: 1, height: 1)
        XCTAssertNoThrow(try fullCrop.validate())

        func expectInvalid(_ label: String,
                           _ mutate: (inout RotationPanoramaManifest.Crop) -> Void) {
            var bad = withCrop
            var crop = bad.crop!
            mutate(&crop)
            bad.crop = crop
            XCTAssertThrowsError(try bad.validate(), "\(label) 应抛 PanoramaFailure") { error in
                XCTAssertTrue(error is PanoramaFailure, "\(label) 实际：\(error)")
            }
        }
        expectInvalid("NaN x") { $0.x = .nan }
        expectInvalid("Infinity y") { $0.y = .infinity }
        expectInvalid("width = 0") { $0.width = 0 }
        expectInvalid("width < 0") { $0.width = -0.1 }
        expectInvalid("height = 0") { $0.height = 0 }
        expectInvalid("height < 0") { $0.height = -0.1 }
        expectInvalid("x < 0") { $0.x = -0.01 }
        expectInvalid("y < 0") { $0.y = -0.01 }
        expectInvalid("x + width > 1") { $0.x = 0.7; $0.width = 0.5 }
        expectInvalid("y + height > 1") { $0.y = 0.7; $0.height = 0.5 }
        expectInvalid("NaN width") { $0.width = .nan }
    }
}
