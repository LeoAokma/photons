import XCTest
import Metal
import PhotonsCore

/// 794 — vignette range expanded (amount up to 300, feather up to 350 %): the estimator searches
/// and reports the new travel, and the shipped kernel actually honours it.
final class VignetteRange794Tests: XCTestCase {

    // MARK: - helpers

    /// CPU copy of `s3_vignette.metal`'s gain at normalised radius `d` (corner = 1), with the
    /// 794 feather clamp (2…350 %).
    private func gainModel(d: Double, amount: Double, midpoint: Double, feather: Double) -> Double {
        let inner = min(1.0, max(0.0, midpoint / 100.0))
        let f = min(3.5, max(0.02, feather / 100.0))
        let hw = max(f * 0.5 * (1.0 - inner), 0.002)
        let lo = inner - hw
        let hi = inner + hw
        let t = min(1.0, max(0.0, (d - lo) / (hi - lo)))
        let s = t * t * (3.0 - 2.0 * t)
        return min(4.0, max(0.0, 1.0 + amount / 100.0 * s))
    }

    private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }

    private func flat(_ value: Double, width: Int, height: Int) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        let v = Float16(value)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            rgba[i] = v; rgba[i + 1] = v; rgba[i + 2] = v; rgba[i + 3] = 1
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-794")
    }

    private func makeGraph(_ image: LinearImage, identity: String = "vignette-range-794") throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        return try RenderGraph(input: RenderInput(image: image, identity: identity))
    }

    private func render(_ graph: RenderGraph, _ edit: EditModel) throws -> DisplayImage {
        let options = RenderOptions(scale: 0.5, display: DisplayOptions(headroom: 1),
                                    useCache: false, wantsPixels: true)
        let result = try graph.render(edit, options: options)
        if let t = result.output { graph.recycle(output: t) }
        return try XCTUnwrap(result.display)
    }

    private func linear(_ code: Double) -> Double {
        code <= 0.04045 ? code / 12.92 : pow((code + 0.055) / 1.055, 2.4)
    }

    private func corner(_ image: DisplayImage) -> Double {
        linear(Double(image.rgba[0]))
    }

    // MARK: - tests

    func testEstimatorRecoversExtendedRangeOnSyntheticKernelFalloff() throws {
        let width = 384, height = 256
        let norm = 0.5 * hypot(Double(width), Double(height))
        let cx = Double(width) / 2.0
        let cy = Double(height) / 2.0
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let dy = Double(y) + 0.5 - cy
            for x in 0..<width {
                let dx = Double(x) + 0.5 - cx
                let d = hypot(dx, dy) / norm
                let observed = 0.18 / gainModel(d: d, amount: 200, midpoint: 70, feather: 300)
                let o = (y * width + x) * 4
                rgba[o] = Float16(observed)
                rgba[o + 1] = Float16(observed)
                rgba[o + 2] = Float16(observed)
                rgba[o + 3] = 1
            }
        }
        let img = LinearImage(width: width, height: height, rgba: rgba,
                              colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-794")
        let est = try XCTUnwrap(VignetteEstimator.estimate(from: img))
        let expectedCorner = 1.0 + 2.0 * smoothstep(0.70 - 0.45, 0.70 + 0.45, 1.0)
        print(String(format: "794 extended synthetic 200/70/300: amount %.1f midpoint %.1f feather %.1f cornerGain %.4f (expected %.4f) residual %.5f samples %d",
                     est.amount, est.midpoint, est.feather, est.cornerGain, expectedCorner,
                     est.residual, est.samples))
        XCTAssertEqual(est.amount, 200, accuracy: 3)
        XCTAssertEqual(est.midpoint, 70, accuracy: 3)
        XCTAssertEqual(est.feather, 300, accuracy: 8)
        XCTAssertLessThan(est.residual, 0.02)
        XCTAssertEqual(est.cornerGain, expectedCorner, accuracy: 0.05)
    }

    func testKernelHonoursExtendedFeatherAndAmount() throws {
        let graph = try makeGraph(flat(0.18, width: 300, height: 200))

        func doc(amount: Double, feather: Double) -> EditModel {
            var edit = EditModel.neutral
            edit.effects.vignetteAmount = amount
            edit.effects.vignetteMidpoint = 70
            edit.effects.vignetteFeather = feather
            return edit
        }
        let a = try render(graph, doc(amount: 200, feather: 100))
        let b = try render(graph, doc(amount: 200, feather: 300))
        let c = try render(graph, doc(amount: 100, feather: 300))
        let aCorner = corner(a), bCorner = corner(b), cCorner = corner(c)
        print(String(format: "794 render corner: A(200/70/100) %.5f B(200/70/300) %.5f C(100/70/300) %.5f · B/A %.4f · B/C %.4f",
                     aCorner, bCorner, cCorner, bCorner / aCorner, bCorner / cCorner))

        // With amount > 0 (brighten corners) a 300 % feather widens the band so the smoothstep at
        // d ≈ 1 is ~0.926 instead of saturating at 1: the corner is *less* bright than at 100 %
        // feather, while the old 1.0 feather clamp renders B byte-identically to A.
        XCTAssertLessThan(bCorner, aCorner * 0.98,
                          "300% feather must change the corner pixels vs 100% (feather clamp > 1.0)")
        XCTAssertGreaterThan(bCorner, cCorner * 1.2,
                             "amount 200 must brighten the corner more than amount 100 (2× cap)")
    }
}
