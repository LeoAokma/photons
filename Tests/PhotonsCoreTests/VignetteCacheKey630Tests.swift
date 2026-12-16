import XCTest
import Metal
import PhotonsCore

/// 630 — S3c's stage cache key is seeded by the upstream linear tail (curve/dehaze), not by the
/// S3 stages that execute after it. A saturation drag must re-run S3 but hit S3c's cached output.
final class VignetteCacheKey630Tests: XCTestCase {

    private func syntheticImage(width: Int = 32, height: Int = 24) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = Float(x) / Float(max(width - 1, 1))
                let v = Float(y) / Float(max(height - 1, 1))
                let base = 0.10 + 0.65 * (0.65 * u + 0.35 * v)
                let o = (y * width + x) * 4
                rgba[o] = Float16(min(1.0, base * 1.25))
                rgba[o + 1] = Float16(base * 0.85)
                rgba[o + 2] = Float16(base * 0.60)
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic")
    }

    private func makeGraph(_ image: LinearImage, identity: String) throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        return try RenderGraph(input: RenderInput(image: image, identity: identity))
    }

    private func documents() -> (docA: EditModel, docB: EditModel, docC: EditModel) {
        var a = EditModel.neutral
        a.color.saturation = 10
        a.effects.vignetteAmount = -40
        var b = a
        b.color.saturation = 60
        var c = b
        c.light.exposure = 0.5
        return (a, b, c)
    }

    private let options = RenderOptions(scale: 0.5, wantsPixels: true)

    func testColorOnlyChangeSkipsTheVignetteStage() throws {
        let image = syntheticImage()
        let graph = try makeGraph(image, identity: "vignette-cache-key-630")
        let (docA, docB, _) = documents()

        let first = try graph.render(docA, options: options)
        XCTAssertTrue(first.trace.executed.contains(.vignette))
        XCTAssertTrue(first.trace.executed.contains(.color))

        let second = try graph.render(docB, options: options)
        XCTAssertTrue(second.trace.skipped.contains(.vignette),
                      "a saturation-only change must hit the cached S3c output")
        XCTAssertTrue(second.trace.executed.contains(.color))
        XCTAssertNotEqual(try XCTUnwrap(second.display).sha256(),
                          try XCTUnwrap(first.display).sha256())
    }

    func testCachedVignetteMatchesAFreshRender() throws {
        let image = syntheticImage()
        let graph = try makeGraph(image, identity: "vignette-cache-key-630")
        let (docA, docB, _) = documents()

        _ = try graph.render(docA, options: options)
        let second = try graph.render(docB, options: options)

        let freshGraph = try makeGraph(image, identity: "vignette-cache-key-630")
        let fresh = try freshGraph.render(docB, options: options)
        XCTAssertEqual(try XCTUnwrap(second.display).sha256(),
                       try XCTUnwrap(fresh.display).sha256(),
                       "the cached S3c output must be B's vignette, not A's")
    }

    func testUpstreamChangeStillRerunsTheVignetteStage() throws {
        let image = syntheticImage()
        let graph = try makeGraph(image, identity: "vignette-cache-key-630")
        let (docA, docB, docC) = documents()

        _ = try graph.render(docA, options: options)
        _ = try graph.render(docB, options: options)
        let third = try graph.render(docC, options: options)
        XCTAssertTrue(third.trace.executed.contains(.vignette),
                      "an exposure change alters the linear input, so S3c must re-run")
    }

    func testNeutralKeyStringsStayPut() {
        let (docA, docB, _) = documents()
        let size = ImageSize(width: 32, height: 24)
        let display = DisplayOptions()
        func keys(_ edit: EditModel) -> StageKeys {
            let links = RenderKeyChain.links(identity: "keyvec-fixture-630",
                                             sourceSize: size, canvas: size, content: size,
                                             edit: edit, display: display)
            return RenderKeyChain.keys(links, identity: "keyvec-fixture-630")
        }
        let a = keys(docA)
        let b = keys(docB)
        XCTAssertNotEqual(a.vignette, b.vignette,
                          "the legacy terminal vignette link still follows saturation")
        XCTAssertEqual(a.vignetteInput, b.vignetteInput,
                       "the S3c cache key is seeded upstream of S3")
    }
}
