import XCTest
import Metal
import PhotonsCore

/// 793 — S3.10's negative Δ may not leave the dark end of the pixel's 4×4 block.
///
/// Before the fix the negative lobe was bounded only by `allowance`; a dark pixel next to a bright
/// neighbour could get a `rangeBudget` of 0.2–0.3 linear from the bilinearly upsampled block range
/// and be driven to ≤ 0, where the output clamp turned it into exact (0, 0, 0) — the pure-black
/// strips the user reported. `codes` below is `255 · luma(out)`, the same formula `SharpenStageTests`
/// uses.
final class SharpenBlackCrushTests: XCTestCase {

    private func makeGraph(_ image: LinearImage, identity: String) throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        return try RenderGraph(input: RenderInput(image: image, identity: identity))
    }

    private func image(_ w: Int, _ h: Int, _ f: (Int, Int) -> Double) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v = Float16(f(x, y))
                let i = (y * w + x) * 4
                rgba[i] = v; rgba[i + 1] = v; rgba[i + 2] = v; rgba[i + 3] = 1
            }
        }
        return LinearImage(width: w, height: h, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic")
    }

    private func render(_ graph: RenderGraph, _ edit: EditModel) throws -> DisplayImage {
        let options = RenderOptions(scale: 1, display: DisplayOptions(headroom: 1),
                                    useCache: false, wantsPixels: true)
        let result = try graph.render(edit, options: options)
        if let t = result.output { graph.recycle(output: t) }
        return try XCTUnwrap(result.display)
    }

    /// codes = 255 · luma(out), the same formula as `SharpenStageTests.codes`.
    private func codes(_ image: DisplayImage) -> [Double] {
        var out = [Double](repeating: 0, count: image.width * image.height)
        for i in 0..<(image.width * image.height) {
            out[i] = 255 * (0.2126 * Double(image.rgba[i * 4])
                            + 0.7152 * Double(image.rgba[i * 4 + 1])
                            + 0.0722 * Double(image.rgba[i * 4 + 2]))
        }
        return out
    }

    private func sharpen(_ amount: Double, radius: Double,
                         detail: Double, masking: Double = 0) -> EditModel {
        var e = EditModel.neutral
        e.sharpen = SharpenGroup(amount: amount, radius: radius,
                                 detail: detail, masking: masking)
        return e
    }

    /// A 4 px checkerboard 0.06 / 0.50 — same fixture as `SharpenStageTests.checker`. Before 793 the
    /// dark cells were crushed to 0 (89480 zero-coded pixels, min 0); after the clamp they stay at
    /// the block's dark end (min ≈ 69 codes).
    func testCheckerDarkCellsAreNotCrushed() throws {
        let img = image(600, 400) { x, y in
            ((x / 4) + (y / 4)) % 2 == 0 ? 0.06 : 0.50
        }
        let graph = try makeGraph(img, identity: "sharpen-black-crush-checker")
        let out = codes(try render(graph, sharpen(100, radius: 3.0, detail: 100, masking: 0)))
        let zeroCount = out.filter { $0 <= 0.001 }.count
        let minCode = out.min() ?? 0
        print(String(format: "793 · 棋盘暗格 · 0 码像素 %d · min %.2f 码", zeroCount, minCode))
        XCTAssertEqual(zeroCount, 0, "棋盘暗格被压成纯黑（\(zeroCount) 个 0 码像素）")
        XCTAssertGreaterThanOrEqual(minCode, 60, "棋盘最小码跌到 \(minCode) 码（应 ≥ 60）")
    }

    /// 600×400 dark noisy band next to a bright field (x < 300: 0.04 ± 0.025 noise, x ≥ 300: 0.45).
    /// The noise is an LCG with seed 0x2545_F491_4F6C_DD1D, one draw per pixel in row-major order
    /// (240000 draws). Before 793 the 150/r2/d100 and 150/r3/d100 cases produced ~20k zero-coded
    /// pixels (min 0); after the clamp all three cases have none and min ≥ 30 codes.
    func testDarkNoisyBandNextToBrightFieldHasNoBlackClip() throws {
        let width = 600, height = 400
        var noise = [Double](repeating: 0, count: width * height)
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        for i in 0..<(width * height) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            noise[i] = Double((state >> 33) % 10_000) / 10_000.0
        }
        let img = image(width, height) { x, y in
            let n = noise[y * width + x]
            return x < 300 ? 0.04 + (n - 0.5) * 0.05 : 0.45
        }
        let graph = try makeGraph(img, identity: "sharpen-black-crush-band")

        let cases: [(amount: Double, radius: Double, detail: Double)] = [
            (50, 2.0, 25),
            (150, 2.0, 100),
            (150, 3.0, 100),
        ]
        for c in cases {
            let out = codes(try render(graph, sharpen(c.amount, radius: c.radius,
                                                      detail: c.detail, masking: 0)))
            let zeroCount = out.filter { $0 <= 0.001 }.count
            let minCode = out.min() ?? 0
            print(String(format: "793 · 暗噪声带 %.0f/%.1f/%.0f · 0 码像素 %d · min %.2f 码",
                         c.amount, c.radius, c.detail, zeroCount, minCode))
            XCTAssertEqual(zeroCount, 0,
                           "\(c.amount)/\(c.radius)/\(c.detail) 出现 \(zeroCount) 个 0 码像素")
            XCTAssertGreaterThanOrEqual(minCode, 30,
                                        "\(c.amount)/\(c.radius)/\(c.detail) 最小码 \(minCode) < 30")
        }
    }
}
