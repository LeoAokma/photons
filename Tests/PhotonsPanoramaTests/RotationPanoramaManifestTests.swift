import XCTest
import Foundation
import PhotonsPanorama

final class RotationPanoramaManifestTests: XCTestCase {

    private func makeSmallPlan() throws -> RotationPanoramaPlan {
        let world = RotationPanoramaTestSupport.World(seed: 782)
        let dir = RotationPanoramaTestSupport.tempDirectory()
        let width = 160, height = 120
        let dims: [(yaw: Double, pitch: Double, roll: Double, hfov: Double)] = [
            (0, 0, 0, 65), (28, 0, 0, 65)
        ]
        var urls: [URL] = []
        for (i, d) in dims.enumerated() {
            let url = dir.appendingPathComponent("manifest-\(i).png")
            try RotationPanoramaTestSupport.renderSource(world: world, width: width, height: height,
                                                         yaw: d.yaw, pitch: d.pitch, roll: d.roll,
                                                         hfov: d.hfov, to: url)
            urls.append(url)
        }
        let sources = try RotationPanoramaTestSupport.sources(from: urls, hfov: 65)
        let poses = dims.map {
            RotationPanoramaTestSupport.pose(yaw: $0.yaw, pitch: $0.pitch, roll: $0.roll,
                                             width: width, height: height, hfov: $0.hfov)
        }
        var options = RotationPanoramaOptions()
        options.refineFocal = false
        options.matchExposure = true
        options.seamSoftness = 4
        options.outputScale = 0.5
        options.workLongSide = 512
        let engine = RotationPanoramaEngine()
        return try engine.plan(sources: sources, poses: poses, projection: .perspective, options: options)
    }

    // ⑱ Manifest 往返、校验与拒绝用例
    func testManifestRoundTripAndValidation() throws {
        let plan = try makeSmallPlan()
        let manifest = RotationPanoramaManifest(plan: plan)
        XCTAssertEqual(manifest.schema, "photons.panorama.rotation")
        XCTAssertEqual(manifest.version, 1)
        XCTAssertEqual(manifest.projection, "perspective")
        try manifest.validate()

        // plan blendMasks -> manifest UInt8 量化误差 ≤ 1/255
        let maskCount = plan.maskWidth * plan.maskHeight
        XCTAssertEqual(manifest.weights.count, plan.sources.count)
        for i in 0..<plan.sources.count {
            XCTAssertEqual(manifest.weights[i].count, maskCount)
            let original = RotationPanoramaTestSupport.maskFloats(plan.blendMasks[i], count: maskCount)
            let bytes = [UInt8](manifest.weights[i])
            for p in stride(from: 0, to: maskCount, by: 7) {
                let recon = Float(bytes[p]) / 255.0
                XCTAssertEqual(recon, original[p], accuracy: 1.0 / 255.0)
            }
        }

        let data = try manifest.encoded()
        let decoded = try RotationPanoramaManifest.decoded(from: data)
        XCTAssertNoThrow(try decoded.validate())
        XCTAssertEqual(decoded.schema, manifest.schema)
        XCTAssertEqual(decoded.version, manifest.version)
        XCTAssertEqual(decoded.projection, manifest.projection)
        XCTAssertEqual(decoded.canvas, manifest.canvas)
        XCTAssertEqual(decoded.frames, manifest.frames)
        XCTAssertEqual(decoded.maskWidth, manifest.maskWidth)
        XCTAssertEqual(decoded.maskHeight, manifest.maskHeight)
        XCTAssertEqual(decoded.exposureGains, manifest.exposureGains)
        XCTAssertEqual(decoded.weights.count, manifest.weights.count)
        for i in 0..<manifest.weights.count {
            let a = [UInt8](decoded.weights[i])
            let b = [UInt8](manifest.weights[i])
            let maxDiff = zip(a, b).map { abs(Float($0) / 255 - Float($1) / 255) }.max() ?? 0
            XCTAssertLessThanOrEqual(maxDiff, 1.0 / 255.0)
        }

        // 编码输出不含源目录路径 / "/Users/"
        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("\"/Users/\""), "encoded 不应含 /Users/")
        XCTAssertFalse(json.contains("/Users/"), "encoded 不应含 /Users/")
        for source in plan.sources {
            XCTAssertFalse(json.contains(source.url.deletingLastPathComponent().path))
            let name = source.url.lastPathComponent
            XCTAssertFalse(name.contains("/"))
        }
        for frame in manifest.frames {
            XCTAssertEqual(frame.filename, (frame.filename as NSString).lastPathComponent)
            XCTAssertFalse(frame.filename.contains("/"))
        }

        // 拒绝用例
        func expectInvalid(_ mutate: (inout RotationPanoramaManifest) -> Void, _ label: String) {
            var bad = decoded
            mutate(&bad)
            XCTAssertThrowsError(try bad.validate(), "\(label) 应抛 PanoramaFailure") { error in
                XCTAssertTrue(error is PanoramaFailure, "\(label) 实际 \(error)")
            }
        }
        expectInvalid({ $0.projection = "perspective " }, "projection 尾空格")
        expectInvalid({ $0.projection = "fisheye" }, "未知 projection")
        expectInvalid({ $0.version = 2 }, "version 2")
        expectInvalid({ $0.schema = "photons.panorama.old" }, "schema 不匹配")
        expectInvalid({ $0.frames.removeLast() }, "少一帧")
        expectInvalid({ $0.weights[0].append(0) }, "weights 长度错")
        expectInvalid({ $0.frames[0].rotation[0] += 0.1 }, "rotation 非正交")
        expectInvalid({ $0.weights.removeLast() }, "weights 数量不一致")
    }
}
