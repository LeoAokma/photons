import XCTest
import Metal
import simd
@testable import PhotonsCore

/// 760 — S1.7's guided refine reads and writes the atlas slice directly instead of copying each
/// slice through two full-canvas `r16Float` scratches (`refine-in` / `refine-out`) with a blit on
/// either side. This suite pins the full-frame display hash before the rewrite, asserts the two
/// refine passes still run once per refine mask in `maskReport.atlasPasses`, and checks that the
/// refined frame actually differs from the unrefined one.
final class Opt760RefineInplaceTests: XCTestCase {

    private static func hash01(_ x: Int, _ y: Int) -> Double {
        var h = UInt32(truncatingIfNeeded: x &* 73_856_093) &+ UInt32(truncatingIfNeeded: y &* 19_349_663)
        h = (h ^ (h >> 13)) &* 2_654_435_761
        h ^= h >> 16
        return Double(h % 1000) / 1000.0
    }

    private func picture(_ width: Int, _ height: Int) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width)
                let v = (Double(y) + 0.5) / Double(height)
                let base = 0.10 + 0.50 * u + 0.15 * v + 0.05 * Self.hash01(x, y)
                let o = (y * width + x) * 4
                rgba[o] = Float16(min(base, 0.98))
                rgba[o + 1] = Float16(min(base * 0.88 + 0.04, 0.98))
                rgba[o + 2] = Float16(min(base * 0.76 + 0.08, 0.98))
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB",
                           decoderVersion: "synthetic-opt760")
    }

    private func makeGraph(_ image: LinearImage) throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        return try RenderGraph(input: RenderInput(image: image, identity: "opt760"))
    }

    private func document(refineA: Double, refineB: Double) -> EditModel {
        var edit = EditModel.neutral
        edit.sharpen = SharpenGroup(amount: 0)
        let radial = Mask(
            id: "opt760-radial",
            name: "Refined radial +0.5 EV",
            feather: 0.15,
            refine: refineA,
            components: [MaskComponent(id: "r1", feather: 0.2, shape: .radialGradient(
                RadialGradientShape(center: NormalizedPoint(0.36, 0.42),
                                    radius: NormalizedPoint(0.22, 0.24), angle: 12)))],
            adjustments: LocalAdjustments(amount: 80, exposure: 0.55, saturation: 12))
        let brush = Mask(
            id: "opt760-brush",
            name: "Refined brush -0.7 EV",
            feather: 0.3,
            refine: refineB,
            components: [MaskComponent(id: "b1", feather: 0.35, shape: .brush(
                BrushShape(size: 0.22, strokes: [
                    Stroke(points: [0.50, 0.28, 0.72, 0.48, 0.82, 0.72],
                           radius: 0.10, feather: 0.35),
                ])))],
            adjustments: LocalAdjustments(amount: 90, exposure: -0.7, contrast: 15))
        edit.masks = [radial, brush]
        return edit
    }

    func testRefineInPlaceMatchesFrozenDisplayHash() throws {
        let image = picture(256, 192)
        let graph = try makeGraph(image)
        let options = RenderOptions(scale: 1, useCache: false, wantsPixels: true)

        // Two refine masks with distinct strength/feather/guided radius. Captured on the pre-760
        // scratch + blit implementation (HEAD cf3a1ba2).
        let expected: [String: String] = [
            "r0.45-r1.0": "0a8b12c36ed75d5c772da2355fa4363fb35370f048f064b8140e83e516811a25",
            "r1.0-r0.45": "5a16a54f303a56439f54c61c0b279a909a2abf7eba0a08b3ace37505af1f3695",
        ]
        for (key, refineA, refineB) in [
            ("r0.45-r1.0", 0.45, 1.0),
            ("r1.0-r0.45", 1.0, 0.45),
        ] {
            let doc = document(refineA: refineA, refineB: refineB)
            let result = try graph.render(doc, options: options)
            let display = try XCTUnwrap(result.display)
            let actual = display.sha256()
            print("opt760 \(key): sha256=\(actual)")
            XCTAssertEqual(actual, expected[key], "\(key): frozen pre-760 display SHA changed")

            let report = try XCTUnwrap(result.maskReport)
            XCTAssertEqual(report.refineMaskCount, 2)
            XCTAssertEqual(report.atlasPasses.filter { $0 == "s1_7_refine_pack" }.count, 2,
                           "\(key): one pack pass per refine mask")
            XCTAssertEqual(report.atlasPasses.filter { $0 == "s1_7_refine_apply" }.count, 2,
                           "\(key): one apply pass per refine mask")

            // The refine must actually have changed the frame.
            let unrefined = document(refineA: 0, refineB: 0)
            let plain = try XCTUnwrap(graph.render(unrefined, options: options).display)
            XCTAssertNotEqual(actual, plain.sha256(), "\(key): refine must change the display")
            let plainReport = try XCTUnwrap(try graph.render(unrefined, options: options).maskReport)
            XCTAssertEqual(plainReport.atlasPasses.filter { $0 == "s1_7_refine_pack" }.count, 0)
            XCTAssertEqual(plainReport.atlasPasses.filter { $0 == "s1_7_refine_apply" }.count, 0)
        }
    }

    /// `PHOTONS_BENCH=1` gated: 4.10 Mpx frame cost with 1 and 3 refine masks, best/p50 of 9 frames.
    func testBenchmarkRefineInPlaceWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("set PHOTONS_BENCH=1 to run the 760 timing panel")
        }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let canvas = ImageSize(width: 2731, height: 1500)
        let graph = try RenderGraph(input: RenderInput(image: picture(canvas.width, canvas.height),
                                                       identity: "opt760-bench"))
        let full = document(refineA: 1.0, refineB: 1.0)
        let third = Mask(
            id: "opt760-third",
            name: "Refined linear +0.3 EV",
            feather: 0.2,
            refine: 1.0,
            components: [MaskComponent(id: "l1", feather: 0.4, shape: .linearGradient(
                LinearGradientShape(start: NormalizedPoint(0.2, 0), end: NormalizedPoint(0.8, 1))))],
            adjustments: LocalAdjustments(amount: 70, exposure: 0.3))
        var one = full
        one.masks = [full.masks[0]]
        var three = full
        three.masks.append(third)
        let options = RenderOptions(scale: 1, useCache: false, wantsPixels: false)
        for (label, doc) in [("1 mask", one), ("3 masks", three)] {
            for _ in 0..<2 { _ = try graph.render(doc, options: options) }
            var times: [Double] = []
            for _ in 0..<9 {
                let result = try graph.render(doc, options: options)
                if let output = result.output { graph.recycle(output: output) }
                times.append(result.trace.gpuMilliseconds)
            }
            times.sort()
            let p50 = times[times.count / 2]
            print(String(format: "opt760 bench refine %@ @4.10Mpx: p50 %.3f ms min %.3f ms",
                         label, p50, times.first ?? 0))
            XCTAssertLessThan(p50, 200, "\(label): structural regression, not jitter")
        }
    }
}
