import XCTest
import Metal
import CryptoKit
import PhotonsCore

/// 779 — `s3_8_guide_apply` skips the coefficient sample / base computation of a band whose
/// amount is 0 (texture band also stays live for a local-texture/sharpen mask).
///
/// The change is a **uniform** branch (every thread in the dispatch sees the same `p`), so the
/// skipped terms were already multiplied by 0. The hashes below were recorded on the lane HEAD
/// *before* the branch was added: whole-frame `display.sha256()` must stay bit for bit identical.
final class Opt779DetailApplyTests: XCTestCase {

    private var neutral: EditModel {
        var e = EditModel.neutral
        e.sharpen = SharpenGroup(amount: 0)
        return e
    }

    private func syntheticCanvas(width: Int = 384, height: Int = 256) -> LinearImage {
        var state: UInt64 = 0x7790_5E3D_1A2B_4C6D
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((state >> 33) % 10_000) / 10_000.0
        }
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                var v = ((x / 3) + (y / 2)) % 2 == 0 ? 0.08 : 0.48
                if x % 23 < 4 { v = 0.74 }
                if y % 31 < 3 { v = 0.04 }
                if x > width * 2 / 3 && y > height / 2 {
                    v = 0.10 + 0.50 * Double(x - width * 2 / 3) / Double(max(1, width / 3))
                }
                v = min(max(v + (next() - 0.5) * 0.05, 0.0), 0.95)
                let i = (y * width + x) * 4
                rgba[i] = Float16(v)
                rgba[i + 1] = Float16(min(max(v * 0.90 + 0.01, 0.0), 1.0))
                rgba[i + 2] = Float16(min(max(v * 0.78 + 0.02, 0.0), 1.0))
                rgba[i + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic")
    }

    private func render(_ graph: RenderGraph, _ edit: EditModel) throws -> DisplayImage {
        let options = RenderOptions(scale: 1, display: DisplayOptions(headroom: 1),
                                    useCache: false, wantsPixels: true)
        let result = try graph.render(edit, options: options)
        if let t = result.output { graph.recycle(output: t) }
        return try XCTUnwrap(result.display)
    }

    /// A radial big enough to cover every pixel (radius is in short-edge units).
    private func fullMask(id: String, texture: Double = 0, sharpen: Double = 0) -> Mask {
        Mask(id: id,
             components: [MaskComponent(id: "c", feather: 0,
                                        shape: .radialGradient(RadialGradientShape(
                                            center: NormalizedPoint(0.5, 0.5),
                                            radius: NormalizedPoint(1.5, 1.5))))],
             adjustments: LocalAdjustments(amount: 100, texture: texture, sharpen: sharpen))
    }

    func testWholeFrameHashesMatchPreOpt779() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let graph = try RenderGraph(input: RenderInput(image: syntheticCanvas(),
                                                       identity: "opt779-detail-apply"))

        var textureOnly = neutral
        textureOnly.effects.texture = 65
        var clarityOnly = neutral
        clarityOnly.effects.clarity = 55
        var both = neutral
        both.effects.texture = 45
        both.effects.clarity = -35
        var localTexture = neutral
        localTexture.masks = [fullMask(id: "m-tex", texture: 60)]
        // `p.g.x > 0` with only local sharpen (`lt == 0`): needTex stays conservatively true.
        var localSharpen = neutral
        localSharpen.masks = [fullMask(id: "m-sharp", sharpen: 60)]

        let cases: [(name: String, edit: EditModel, expected: String)] = [
            ("texture-only", textureOnly,
             "74f166faf8dd7a4bc58c62ce6558b5bcb171f36a9ec901d0571c1b7f6bb54d20"),
            ("clarity-only", clarityOnly,
             "22305930151323d8ffe46e5e8d475639323256f7285dc7921cba7744a0665283"),
            ("both", both,
             "e7cdd1efde6f83e044921b0469ede1344da266b8c304439a150c66653a2ec876"),
            ("local-texture-only", localTexture,
             "92ef0e11220729a9e621a01c944a9c8f42e50b6d5dbcd85dee757b002ea46b2e"),
            ("local-sharpen-only", localSharpen,
             "a7a228e621bd283a520b7732ef8e00341576e18b10ed99554458a4633a9b7037"),
        ]
        for c in cases {
            let display = try render(graph, c.edit)
            let hash = display.sha256()
            print("Opt779 · \(c.name) · \(display.width)x\(display.height) · sha256=\(hash)")
            XCTAssertEqual(hash, c.expected, "\(c.name): 逐位金值漂移")
        }
    }
}
