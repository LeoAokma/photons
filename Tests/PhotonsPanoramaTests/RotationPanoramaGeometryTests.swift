import XCTest
import Foundation
import CoreGraphics
import PhotonsPanorama

final class RotationPanoramaGeometryTests: XCTestCase {

    private struct SplitMix {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Double {
            Double(next() >> 11) / Double(1 << 53)
        }
        mutating func range(_ lo: Double, _ hi: Double) -> Double {
            lo + (hi - lo) * unit()
        }
    }

    // ① Euler 往返
    func testEulerRoundTrip() {
        var rng = SplitMix(state: 0x782)
        for i in 0..<200 {
            let yaw = rng.range(-180, 180)
            let pitch = rng.range(-80, 80)
            let roll = rng.range(-180, 180)
            let r = RotationPanoramaGeometry.rotation(yawDegrees: yaw, pitchDegrees: pitch,
                                                      rollDegrees: roll)
            guard let e = RotationPanoramaGeometry.euler(fromRotation: r) else {
                XCTFail("case \(i) euler nil")
                continue
            }
            func wrap(_ a: Double, _ b: Double) -> Double {
                var d = a - b
                while d > 180 { d -= 360 }
                while d < -180 { d += 360 }
                return d
            }
            XCTAssertEqual(wrap(e.yaw, yaw), 0, accuracy: 1e-9, "yaw case \(i)")
            XCTAssertEqual(e.pitch, pitch, accuracy: 1e-9, "pitch case \(i)")
            XCTAssertEqual(wrap(e.roll, roll), 0, accuracy: 1e-9, "roll case \(i)")
        }
    }

    // ② 符号/约定
    func testSignConventions() throws {
        let f = 100.0
        let canvas = RotationPanoramaCanvas(projection: .spherical, width: 800, height: 600,
                                            focalPixels: f, originX: 10, originY: 20,
                                            hfovDegrees: 360, vfovDegrees: 180, outputScale: 1)
        let yawR = RotationPanoramaGeometry.rotation(yawDegrees: 30, pitchDegrees: 0, rollDegrees: 0)
        let yawDir = RotationPanoramaTestSupport.mulVec3(yawR, SIMD3<Double>(0, 0, 1))
        let yawPoint = try XCTUnwrap(RotationPanoramaGeometry.projectRay(yawDir, canvas: canvas))
        XCTAssertEqual(Double(yawPoint.x), 10.0 + f * .pi / 6.0, accuracy: 1e-9)
        XCTAssertEqual(Double(yawPoint.y), 20.0, accuracy: 1e-9)

        let pitchR = RotationPanoramaGeometry.rotation(yawDegrees: 0, pitchDegrees: 20, rollDegrees: 0)
        let pitchDir = RotationPanoramaTestSupport.mulVec3(pitchR, SIMD3<Double>(0, 0, 1))
        let pitchPoint = try XCTUnwrap(RotationPanoramaGeometry.projectRay(pitchDir, canvas: canvas))
        XCTAssertEqual(Double(pitchPoint.x), 10.0, accuracy: 1e-9)
        XCTAssertEqual(Double(pitchPoint.y), 20.0 - f * (20.0 * .pi / 180.0), accuracy: 1e-9)

        let rollR = RotationPanoramaGeometry.rotation(yawDegrees: 0, pitchDegrees: 0, rollDegrees: 90)
        let rollDir = RotationPanoramaTestSupport.mulVec3(rollR, SIMD3<Double>(1, 0, 0))
        XCTAssertEqual(rollDir.x, 0, accuracy: 1e-9)
        XCTAssertEqual(rollDir.y, 1, accuracy: 1e-9)
        XCTAssertEqual(rollDir.z, 0, accuracy: 1e-9)
    }

    // ③ 三投影往返
    func testProjectionRoundTrip() throws {
        var rng = SplitMix(state: 0x333)
        for projection in RotationPanoramaProjection.allCases {
            let canvas = RotationPanoramaCanvas(projection: projection, width: 1000, height: 800,
                                                focalPixels: 220, originX: 400, originY: 300,
                                                hfovDegrees: 120, vfovDegrees: 90, outputScale: 1)
            var tested = 0
            while tested < 500 {
                var d = SIMD3<Double>(rng.range(-1, 1), rng.range(-1, 1), rng.range(-1, 1))
                let len = (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
                if len < 1e-3 || !len.isFinite { continue }
                d /= len
                if projection == .perspective && d.z <= 0.05 { continue }
                if projection == .cylindrical {
                    let r = (d.x * d.x + d.z * d.z).squareRoot()
                    if r <= 0.05 { continue }
                }
                guard let p = RotationPanoramaGeometry.projectRay(d, canvas: canvas) else {
                    XCTFail("\(projection) 有效射线投影返回 nil")
                    continue
                }
                guard let back = RotationPanoramaGeometry.unprojectCanvasPoint(p, canvas: canvas) else {
                    XCTFail("\(projection) 反投影返回 nil")
                    continue
                }
                let dot = back.x * d.x + back.y * d.y + back.z * d.z
                XCTAssertGreaterThanOrEqual(dot, 1.0 - 1e-12, "\(projection) dot=\(dot)")
                tested += 1
            }
            if projection == .perspective {
                XCTAssertNil(RotationPanoramaGeometry.projectRay(SIMD3<Double>(0, 0, -1), canvas: canvas))
                XCTAssertNil(RotationPanoramaGeometry.projectRay(SIMD3<Double>(1, 0, 0), canvas: canvas))
            }
        }
    }

    // ④ 源↔画布往返（三投影）
    func testSourceCanvasRoundTrip() throws {
        let sources = [
            RotationPanoramaSource(url: URL(fileURLWithPath: "/tmp/a.png"), width: 640, height: 480,
                                   isRAW: false, initialHFOVDegrees: 65, focalFromEXIF: false),
            RotationPanoramaSource(url: URL(fileURLWithPath: "/tmp/b.png"), width: 640, height: 480,
                                   isRAW: false, initialHFOVDegrees: 65, focalFromEXIF: false),
            RotationPanoramaSource(url: URL(fileURLWithPath: "/tmp/c.png"), width: 640, height: 480,
                                   isRAW: false, initialHFOVDegrees: 65, focalFromEXIF: false)
        ]
        let poses = [
            RotationPanoramaTestSupport.pose(yaw: 0, pitch: 0, roll: 0, width: 640, height: 480, hfov: 60),
            RotationPanoramaTestSupport.pose(yaw: 18, pitch: 5, roll: 2, width: 640, height: 480, hfov: 60),
            RotationPanoramaTestSupport.pose(yaw: 36, pitch: -4, roll: -2, width: 640, height: 480, hfov: 60)
        ]
        var rng = SplitMix(state: 0x444)
        for projection in RotationPanoramaProjection.allCases {
            let canvas = try RotationPanoramaGeometry.fitCanvas(sources: sources, poses: poses,
                                                                projection: projection, outputScale: 0.5)
            for i in 0..<uses(sources.count) {
                for _ in 0..<40 {
                    let p = CGPoint(x: rng.range(0, Double(sources[i].width)),
                                    y: rng.range(0, Double(sources[i].height)))
                    guard let cp = RotationPanoramaGeometry.canvasPoint(forSourcePoint: p, pose: poses[i],
                                                                       source: sources[i], canvas: canvas) else {
                        continue
                    }
                    guard let back = RotationPanoramaGeometry.sourcePoint(forCanvasPoint: cp, pose: poses[i],
                                                                         source: sources[i], canvas: canvas) else {
                        XCTFail("\(projection) sourcePoint nil")
                        continue
                    }
                    XCTAssertEqual(Double(back.x), Double(p.x), accuracy: 1e-6)
                    XCTAssertEqual(Double(back.y), Double(p.y), accuracy: 1e-6)
                }
            }
        }
    }

    private func uses(_ n: Int) -> Int { n }

    // ⑤ 画布 fit（透视）
    func testFitCanvasPerspective() throws {
        let sources = (0..<2).map {
            RotationPanoramaSource(url: URL(fileURLWithPath: "/tmp/p\($0).png"), width: 400, height: 300,
                                   isRAW: false, initialHFOVDegrees: 60, focalFromEXIF: false)
        }
        let poses = [
            RotationPanoramaTestSupport.pose(yaw: 0, pitch: 0, roll: 0, width: 400, height: 300, hfov: 60),
            RotationPanoramaTestSupport.pose(yaw: 30, pitch: 0, roll: 0, width: 400, height: 300, hfov: 60)
        ]
        let canvas = try RotationPanoramaGeometry.fitCanvas(sources: sources, poses: poses,
                                                            projection: .perspective, outputScale: 1.0)
        XCTAssertGreaterThan(canvas.width, 1)
        XCTAssertGreaterThan(canvas.height, 1)
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 400, y: 0),
                       CGPoint(x: 0, y: 300), CGPoint(x: 400, y: 300)]
        for i in 0..<2 {
            for corner in corners {
                let point = try XCTUnwrap(RotationPanoramaGeometry.canvasPoint(
                    forSourcePoint: corner, pose: poses[i], source: sources[i], canvas: canvas))
                XCTAssertGreaterThanOrEqual(Double(point.x), -0.01)
                XCTAssertLessThanOrEqual(Double(point.x), Double(canvas.width) + 0.01)
                XCTAssertGreaterThanOrEqual(Double(point.y), -0.01)
                XCTAssertLessThanOrEqual(Double(point.y), Double(canvas.height) + 0.01)
            }
        }
        let poses2 = [
            RotationPanoramaTestSupport.pose(yaw: 0, pitch: 0, roll: 0, width: 400, height: 300, hfov: 70),
            RotationPanoramaTestSupport.pose(yaw: 100, pitch: 0, roll: 0, width: 400, height: 300, hfov: 70)
        ]
        XCTAssertThrowsError(try RotationPanoramaGeometry.fitCanvas(sources: sources, poses: poses2,
                                                                    projection: .perspective, outputScale: 1.0)) { error in
            XCTAssertTrue(error is PanoramaFailure, "应抛 PanoramaFailure，实际 \(error)")
        }
    }

    // ⑥ 画布 fit（球/柱）
    func testFitCanvasSphericalCylindrical() throws {
        let sources = (0..<2).map {
            RotationPanoramaSource(url: URL(fileURLWithPath: "/tmp/s\($0).png"), width: 400, height: 300,
                                   isRAW: false, initialHFOVDegrees: 60, focalFromEXIF: false)
        }
        let poses = [
            RotationPanoramaTestSupport.pose(yaw: 0, pitch: 0, roll: 0, width: 400, height: 300, hfov: 60),
            RotationPanoramaTestSupport.pose(yaw: 30, pitch: 0, roll: 0, width: 400, height: 300, hfov: 60)
        ]
        let spherical = try RotationPanoramaGeometry.fitCanvas(sources: sources, poses: poses,
                                                               projection: .spherical, outputScale: 1.0)
        XCTAssertTrue(spherical.hfovDegrees >= 45 && spherical.hfovDegrees <= 100,
                      "spherical hfov=\(spherical.hfovDegrees)")
        XCTAssertTrue(spherical.vfovDegrees >= 15 && spherical.vfovDegrees <= 60,
                      "spherical vfov=\(spherical.vfovDegrees)")
        let cylindrical = try RotationPanoramaGeometry.fitCanvas(sources: sources, poses: poses,
                                                                 projection: .cylindrical, outputScale: 1.0)
        XCTAssertTrue(cylindrical.hfovDegrees >= 45 && cylindrical.hfovDegrees <= 100,
                      "cylindrical hfov=\(cylindrical.hfovDegrees)")
        XCTAssertTrue(cylindrical.vfovDegrees >= 15 && cylindrical.vfovDegrees <= 60,
                      "cylindrical vfov=\(cylindrical.vfovDegrees)")

        let sixSources = (0..<6).map {
            RotationPanoramaSource(url: URL(fileURLWithPath: "/tmp/f\($0).png"), width: 400, height: 300,
                                   isRAW: false, initialHFOVDegrees: 70, focalFromEXIF: false)
        }
        let sixPoses = (0..<6).map {
            RotationPanoramaTestSupport.pose(yaw: Double($0 * 60), pitch: 0, roll: 0,
                                             width: 400, height: 300, hfov: 70)
        }
        let fullSphere = try RotationPanoramaGeometry.fitCanvas(sources: sixSources, poses: sixPoses,
                                                                projection: .spherical, outputScale: 1.0)
        XCTAssertEqual(fullSphere.width, Int((2.0 * Double.pi * fullSphere.focalPixels).rounded()))
        XCTAssertTrue(fullSphere.hfovDegrees >= 359 && fullSphere.hfovDegrees <= 361)
        let fullCyl = try RotationPanoramaGeometry.fitCanvas(sources: sixSources, poses: sixPoses,
                                                             projection: .cylindrical, outputScale: 1.0)
        XCTAssertEqual(fullCyl.width, Int((2.0 * Double.pi * fullCyl.focalPixels).rounded()))
        XCTAssertTrue(fullCyl.hfovDegrees >= 359 && fullCyl.hfovDegrees <= 361)
        XCTAssertGreaterThan(fullCyl.height, 0)
    }

    // ⑳ 解码入口（非 RAW PNG 硬性 + RAW 可选条件断言）
    func testSourceReadEntry() throws {
        let dir = RotationPanoramaTestSupport.tempDirectory()
        let png = dir.appendingPathComponent("tiny.png")
        try RotationPanoramaTestSupport.writeSolidPNG(r: 0.3, g: 0.3, b: 0.3,
                                                      width: 8, height: 8, to: png)
        let assumed = 55.0
        let source = try RotationPanoramaSource.read(url: png, assumedHFOVDegrees: assumed)
        XCTAssertFalse(source.isRAW)
        XCTAssertEqual(source.width, 8)
        XCTAssertEqual(source.height, 8)
        XCTAssertFalse(source.focalFromEXIF)
        XCTAssertEqual(source.initialHFOVDegrees, assumed, accuracy: 1e-12)
        try source.checkUnchanged()

        let overridden = try RotationPanoramaSource.read(url: png, focal35mmOverride: 36)
        XCTAssertTrue(overridden.focalFromEXIF)
        let expected = 2.0 * atan(18.0 / 36.0) * 180.0 / .pi
        XCTAssertEqual(overridden.initialHFOVDegrees, expected, accuracy: 1e-9)

        if let rawPath = ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"], !rawPath.isEmpty,
           FileManager.default.fileExists(atPath: rawPath) {
            let url = URL(fileURLWithPath: rawPath)
            let raw = try RotationPanoramaSource.read(url: url)
            XCTAssertTrue(raw.isRAW)
            XCTAssertGreaterThan(raw.width, 0)
            XCTAssertGreaterThan(raw.height, 0)
            XCTAssertTrue(raw.initialHFOVDegrees.isFinite)
            XCTAssertGreaterThanOrEqual(raw.initialHFOVDegrees, 10)
            XCTAssertLessThanOrEqual(raw.initialHFOVDegrees, 150)
            print("RAW_READ \(raw.width)x\(raw.height) hfov=\(raw.initialHFOVDegrees) exif=\(raw.focalFromEXIF)")
        } else {
            print("RAW_READ skipped: PHOTONS_TEST_RAW 未设置")
        }
    }
}
