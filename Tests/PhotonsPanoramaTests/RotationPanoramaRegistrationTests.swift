import XCTest
import Foundation
import CoreGraphics
import PhotonsPanorama

final class RotationPanoramaRegistrationTests: XCTestCase {

    private func rotationErrorDegrees(est: [Double], truth: [Double]) -> Double {
        let prod = RotationPanoramaTestSupport.mul3(est, transpose3(truth))
        let trace = prod[0] + prod[4] + prod[8]
        let c = min(1.0, max(-1.0, (trace - 1.0) / 2.0))
        return acos(c) * 180.0 / Double.pi
    }

    private func transpose3(_ r: [Double]) -> [Double] {
        [r[0], r[3], r[6], r[1], r[4], r[7], r[2], r[5], r[8]]
    }

    private struct Dim {
        var yaw: Double
        var pitch: Double
        var roll: Double
        var hfov: Double
    }

    private func renderFixture(_ dims: [Dim], width: Int, height: Int,
                               world: RotationPanoramaTestSupport.World = .init(seed: 782),
                               assumedHFOV: Double? = nil) throws -> (urls: [URL], sources: [RotationPanoramaSource], truth: [[Double]]) {
        let dir = RotationPanoramaTestSupport.tempDirectory()
        var urls: [URL] = []
        var truth: [[Double]] = []
        for (i, d) in dims.enumerated() {
            let url = dir.appendingPathComponent("reg\(i).png")
            try RotationPanoramaTestSupport.renderSource(world: world, width: width, height: height,
                                                         yaw: d.yaw, pitch: d.pitch, roll: d.roll,
                                                         hfov: d.hfov, to: url)
            urls.append(url)
            truth.append(RotationPanoramaTestSupport.rotMatrix(yaw: d.yaw, pitch: d.pitch, roll: d.roll))
        }
        let sources = try urls.map {
            try RotationPanoramaSource.read(url: $0, assumedHFOVDegrees: assumedHFOV ?? dims[0].hfov)
        }
        return (urls, sources, truth)
    }

    // ⑦ 配准基准（3 帧，3D 旋转）
    func testThreeFrameRegistrationBaseline() throws {
        let width = 640, height = 480
        let dims = [
            Dim(yaw: 0, pitch: 0, roll: 0, hfov: 65),
            Dim(yaw: 28, pitch: 10, roll: 4, hfov: 65),
            Dim(yaw: 56, pitch: -6, roll: -3, hfov: 65)
        ]
        let fixture = try renderFixture(dims, width: width, height: height)
        let grays = try fixture.urls.map {
            try RotationPanoramaTestSupport.grayRaster(url: $0, workLongSide: 800)
        }
        var options = RotationPanoramaOptions()
        options.assumedHFOVDegrees = 65
        options.workLongSide = 800
        options.refineFocal = true
        options.projection = .spherical
        let started = Date()
        let result = try RotationPanoramaRegistration.register(sources: fixture.sources, gray: grays,
                                                              options: options,
                                                              cancellation: PanoramaCancellation(),
                                                              progress: { _ in })
        let elapsed = Date().timeIntervalSince(started)
        print("REG_BASELINE elapsed=\(elapsed) focalScale=\(result.focalScale) median=\(result.medianResidualPixels) rms=\(result.rmsResidualPixels)")
        XCTAssertGreaterThanOrEqual(result.pairs.count, 2)
        for pair in result.pairs {
            XCTAssertGreaterThanOrEqual(pair.inlierCount, 40, "pair \(pair.a)-\(pair.b) inliers=\(pair.inlierCount)")
            print("REG_BASELINE pair \(pair.a)-\(pair.b) inliers=\(pair.inlierCount) matches=\(pair.matchCount) focal=\(pair.focalScale) median=\(pair.medianResidualPixels)")
        }
        XCTAssertGreaterThanOrEqual(result.focalScale, 0.98)
        XCTAssertLessThanOrEqual(result.focalScale, 1.02)
        XCTAssertLessThanOrEqual(result.medianResidualPixels, 0.6)
        for i in 0..<3 {
            let err = rotationErrorDegrees(est: result.poses[i].rotation, truth: fixture.truth[i])
            print("REG_BASELINE frame \(i) rotErrDeg=\(err) hfov=\(result.poses[i].hfovDegrees)")
            XCTAssertLessThanOrEqual(err, 0.25, "frame \(i) rotation error \(err)°")
        }
    }

    // ⑧ 纯 pitch（倾斜维度）
    func testPurePitchRegistration() throws {
        let width = 640, height = 480
        let dims = [
            Dim(yaw: 0, pitch: 0, roll: 0, hfov: 65),
            Dim(yaw: 0, pitch: 25, roll: 0, hfov: 65)
        ]
        let fixture = try renderFixture(dims, width: width, height: height)
        var options = RotationPanoramaOptions()
        options.assumedHFOVDegrees = 65
        options.refineFocal = false
        options.projection = .cylindrical
        options.workLongSide = 800
        let engine = RotationPanoramaEngine()
        let started = Date()
        let plan = try engine.analyze(urls: fixture.urls, options: options)
        let elapsed = Date().timeIntervalSince(started)
        let pose = plan.poses[1]
        print("REG_PITCH elapsed=\(elapsed) yaw=\(pose.yawDegrees) pitch=\(pose.pitchDegrees) roll=\(pose.rollDegrees) median=\(plan.registrationMedianResidual)")
        XCTAssertEqual(pose.pitchDegrees, 25.0, accuracy: 0.2)
        XCTAssertEqual(pose.yawDegrees, 0.0, accuracy: 0.2)
        XCTAssertEqual(pose.rollDegrees, 0.0, accuracy: 0.2)
        XCTAssertLessThanOrEqual(plan.registrationMedianResidual, 0.6)
    }

    // ⑨ 焦距纠正
    func testFocalLengthRefinement() throws {
        let width = 560, height = 420
        let dims = [
            Dim(yaw: 0, pitch: 0, roll: 0, hfov: 60),
            Dim(yaw: 28, pitch: 6, roll: 3, hfov: 60),
            Dim(yaw: 56, pitch: -5, roll: -2, hfov: 60)
        ]
        let fixture = try renderFixture(dims, width: width, height: height, assumedHFOV: 70)
        let grays = try fixture.urls.map {
            try RotationPanoramaTestSupport.grayRaster(url: $0, workLongSide: 800)
        }

        var refined = RotationPanoramaOptions()
        refined.assumedHFOVDegrees = 70
        refined.workLongSide = 800
        refined.refineFocal = true
        refined.projection = .spherical
        let result = try RotationPanoramaRegistration.register(sources: fixture.sources, gray: grays,
                                                              options: refined,
                                                              cancellation: PanoramaCancellation(),
                                                              progress: { _ in })
        print("REG_FOCAL refined focalScale=\(result.focalScale) median=\(result.medianResidualPixels)")
        XCTAssertGreaterThanOrEqual(result.focalScale, 1.19)
        XCTAssertLessThanOrEqual(result.focalScale, 1.24)
        for i in 0..<3 {
            XCTAssertEqual(result.poses[i].hfovDegrees, 60.0, accuracy: 1.2,
                           "frame \(i) hfov=\(result.poses[i].hfovDegrees)")
            let err = rotationErrorDegrees(est: result.poses[i].rotation, truth: fixture.truth[i])
            XCTAssertLessThanOrEqual(err, 0.35, "frame \(i) rotation error \(err)°")
        }

        var fixed = refined
        fixed.refineFocal = false
        do {
            let fixedResult = try RotationPanoramaRegistration.register(sources: fixture.sources, gray: grays,
                                                                       options: fixed,
                                                                       cancellation: PanoramaCancellation(),
                                                                       progress: { _ in })
            print("REG_FOCAL fixed returned focalScale=\(fixedResult.focalScale) median=\(fixedResult.medianResidualPixels) pairs=\(fixedResult.pairs.map { ($0.inlierCount, $0.medianResidualPixels) })")
            XCTAssertEqual(fixedResult.focalScale, 1.0, accuracy: 1e-12)
            for pose in fixedResult.poses {
                XCTAssertEqual(pose.hfovDegrees, 70.0, accuracy: 0.01)
            }
        } catch let failure as PanoramaFailure {
            print("REG_FOCAL fixed threw PanoramaFailure: \(failure.message)")
        }
    }

    // ⑩ 拒绝不造图
    func testRejectionCases() throws {
        let dir = RotationPanoramaTestSupport.tempDirectory()
        let engine = RotationPanoramaEngine()
        var options = RotationPanoramaOptions()
        options.assumedHFOVDegrees = 65
        options.workLongSide = 512

        // 均匀灰 3 帧
        var grayURLs: [URL] = []
        for i in 0..<3 {
            let url = dir.appendingPathComponent("gray\(i).png")
            try RotationPanoramaTestSupport.writeSolidPNG(r: 0.25, g: 0.25, b: 0.25,
                                                          width: 240, height: 180, to: url)
            grayURLs.append(url)
        }
        XCTAssertThrowsError(try engine.analyze(urls: grayURLs, options: options)) { error in
            XCTAssertTrue(error is PanoramaFailure, "均匀灰应抛 PanoramaFailure，实际 \(error)")
        }

        // 一帧来自另一块 world
        let worldA = RotationPanoramaTestSupport.World(seed: 782)
        let worldB = RotationPanoramaTestSupport.World(seed: 9001)
        let a0 = dir.appendingPathComponent("a0.png")
        let a1 = dir.appendingPathComponent("a1.png")
        let b2 = dir.appendingPathComponent("孤立帧.png")
        try RotationPanoramaTestSupport.renderSource(world: worldA, width: 260, height: 200,
                                                     yaw: 0, pitch: 0, roll: 0, hfov: 65, to: a0)
        try RotationPanoramaTestSupport.renderSource(world: worldA, width: 260, height: 200,
                                                     yaw: 28, pitch: 0, roll: 0, hfov: 65, to: a1)
        try RotationPanoramaTestSupport.renderSource(world: worldB, width: 260, height: 200,
                                                     yaw: 0, pitch: 0, roll: 0, hfov: 65, to: b2)
        XCTAssertThrowsError(try engine.analyze(urls: [a0, a1, b2], options: options)) { error in
            guard let failure = error as? PanoramaFailure else {
                XCTFail("应抛 PanoramaFailure，实际 \(error)")
                return
            }
            print("REJECT different frame message: \(failure.message)")
            XCTAssertTrue(failure.message.contains("孤立帧.png"),
                          "错误消息应包含缺失帧文件名，实际：\(failure.message)")
        }

        // 两帧之外再含 0 特征帧
        let flat = dir.appendingPathComponent("flat.png")
        try RotationPanoramaTestSupport.writeSolidPNG(r: 0.25, g: 0.25, b: 0.25,
                                                      width: 260, height: 200, to: flat)
        XCTAssertThrowsError(try engine.analyze(urls: [a0, a1, flat], options: options)) { error in
            XCTAssertTrue(error is PanoramaFailure, "0 特征帧应抛 PanoramaFailure，实际 \(error)")
        }
    }
}
