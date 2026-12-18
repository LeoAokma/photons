import XCTest
import PhotonsCore
import Metal

/// 753 — when S1's own slot hits, S0's output is dead: its only consumer is S1's hit branch, which
/// reads `s1Entry.texture` instead of `current`. With a squeezed generic cache (the 60 Mpx export's
/// 1.5 GB cannot keep S0 around) the walk used to run the whole geometry pass before reaching that
/// hit and discarding its output. The short-circuit skips S0, records it as skipped (`executed: false`)
/// and lets the adjacent `.sceneLinear` hit branch pick `s1Entry` up.
final class Opt753SkipDeadGeometryTests: XCTestCase {

    // MARK: - fixtures

    private func rampImage(width: Int = 256, height: Int = 192) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let v = Float(0.02 + 0.96 * Double(x) / Double(max(width - 1, 1)))
                rgba[o] = Float16(v)
                rgba[o + 1] = Float16(v * 0.95)
                rgba[o + 2] = Float16(v * 0.9)
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic")
    }

    /// One byte of generic cache budget: the cache keeps only its newest entry, so S0 is evicted long
    /// before the next frame and only the dedicated `s1Entry` slot survives — the exact 60 Mpx squeeze
    /// that motivated 753, at a fixture size that runs in milliseconds.
    private func makeGraph(_ image: LinearImage, identity: String = "753-skip-dead-s0",
                           budget: Int = 1) throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        return try RenderGraph(input: RenderInput(image: image, identity: identity),
                               cacheBudgetBytes: budget)
    }

    private func baseDocument() -> EditModel {
        var edit = EditModel.neutral
        edit.light.exposure = 0.35
        edit.light.contrast = 12
        edit.light.highlights = -20
        edit.light.shadows = 15
        edit.color.vibrance = 6
        edit.color.saturation = 4
        return edit
    }

    /// Blue edit: only S3's colour material moves, so `s1Key` (and S0's key) stay put.
    private func downstreamEdit(_ doc: EditModel) -> EditModel {
        var out = doc
        out.color.vibrance += 14
        out.color.saturation += 9
        return out
    }

    /// Red edit: exposure is inside S1's material, so `s1Key` moves and both S0 and S1 must run.
    private func s1InputEdit(_ doc: EditModel) -> EditModel {
        var out = doc
        out.light.exposure += 0.2
        return out
    }

    private func render(_ graph: RenderGraph, _ edit: EditModel,
                        useCache: Bool = true) throws -> RenderResult {
        let options = RenderOptions(scale: 1, useCache: useCache, wantsPixels: true)
        let result = try graph.render(edit, options: options)
        if let out = result.output { graph.recycle(output: out) }
        return result
    }

    private func display(_ result: RenderResult) throws -> DisplayImage {
        try XCTUnwrap(result.display)
    }

    // MARK: - ① dead S0 is skipped on a downstream edit

    func testDownstreamEditSkipsDeadGeometryAndSkipsPass() throws {
        let image = rampImage()
        let a = baseDocument()
        let b = downstreamEdit(a)
        let graph = try makeGraph(image)

        let coldA = try render(graph, a)
        XCTAssertEqual(graph.stageRuns[.geometry] ?? 0, 1, "the cold frame must run S0")
        XCTAssertEqual(graph.s1Passes, 1, "the cold frame must run S1")
        XCTAssertEqual(graph.s1Hits, 0)

        let geometryBefore = graph.stageRuns[.geometry] ?? 0
        let s1RunsBefore = graph.s1Passes
        let s1HitsBefore = graph.s1Hits
        let s0HitsBefore = graph.stageHits[.geometry] ?? 0

        let cachedB = try render(graph, b)
        let geometryAfter = graph.stageRuns[.geometry] ?? 0
        let s1HitsAfter = graph.s1Hits
        print("753 COUNTS cached downstream: geometryRuns \(geometryBefore)→\(geometryAfter) "
              + "s1Runs=\(graph.s1Passes) s1Hits \(s1HitsBefore)→\(s1HitsAfter) "
              + "trace executed=\(cachedB.trace.executed.map(\.short)) "
              + "skipped=\(cachedB.trace.skipped.map(\.short))")

        XCTAssertEqual(geometryAfter, geometryBefore, "a dead S0 must not run when S1's slot hits")
        XCTAssertFalse(cachedB.trace.executed.contains(.geometry),
                       "geometry must be absent from this frame's executed stages")
        XCTAssertTrue(cachedB.trace.skipped.contains(.geometry),
                      "geometry is skipped, recorded with executed: false")
        XCTAssertEqual(s1HitsAfter, s1HitsBefore + 1, "S1's dedicated slot must serve this frame")
        XCTAssertEqual(graph.s1Passes, s1RunsBefore, "S1 must not re-run for a blue edit")
        XCTAssertEqual(graph.stageRuns[.sceneLinear] ?? 0, s1RunsBefore)
        XCTAssertGreaterThan(graph.stageHits[.geometry] ?? 0, s0HitsBefore,
                             "the skipped S0 is counted through the trace's skipped list")

        // The skipped-S0 frame must be the exact pixels a frame that really ran S0 produces.
        let reference = try makeGraph(image)
        let cold = try render(reference, b, useCache: false)
        XCTAssertEqual(reference.stageRuns[.geometry] ?? 0, 1,
                       "the cache-off reference graph ran S0")
        XCTAssertEqual(try display(cachedB).sha256(), try display(cold).sha256(),
                       "skipping dead S0 changed the frame's pixels")
        XCTAssertNotEqual(try display(coldA).sha256(), try display(cachedB).sha256(),
                          "the downstream edit must actually change the picture")
    }

    // MARK: - ② an S1 input change must still run S0 and S1

    func testS1InputEditStillRunsGeometryAndS1() throws {
        let image = rampImage()
        let a = baseDocument()
        let c = s1InputEdit(a)
        let graph = try makeGraph(image)

        _ = try render(graph, a)
        let geometryBefore = graph.stageRuns[.geometry] ?? 0
        let s1RunsBefore = graph.s1Passes
        let s1HitsBefore = graph.s1Hits

        let cachedC = try render(graph, c)
        let geometryAfter = graph.stageRuns[.geometry] ?? 0
        print("753 COUNTS S1-input edit: geometryRuns \(geometryBefore)→\(geometryAfter) "
              + "s1Runs \(s1RunsBefore)→\(graph.s1Passes) s1Hits \(s1HitsBefore)→\(graph.s1Hits) "
              + "trace executed=\(cachedC.trace.executed.map(\.short))")

        XCTAssertTrue(cachedC.trace.executed.contains(.geometry),
                      "an S1 input edit invalidates S1, so S0 must execute")
        XCTAssertTrue(cachedC.trace.executed.contains(.sceneLinear))
        XCTAssertEqual(geometryAfter, geometryBefore + 1,
                       "geometry must run once for an S1 input change")
        XCTAssertEqual(graph.s1Passes, s1RunsBefore + 1,
                       "S1 must run once for an S1 input change")
        XCTAssertEqual(graph.s1Hits, s1HitsBefore,
                       "an S1 input change must not hit S1's slot")

        let cold = try render(try makeGraph(image), c, useCache: false)
        XCTAssertEqual(try display(cachedC).sha256(), try display(cold).sha256(),
                       "the re-rendered S1/S0 frame differs from a cold render")
    }

    // MARK: - ③ the structural precondition

    func testGeometryIsImmediatelyFollowedBySceneLinearInPipelineOrder() {
        let order = RenderStage.order
        let index = try? XCTUnwrap(order.firstIndex(of: .geometry))
        XCTAssertNotNil(index, "geometry must be in RenderStage.order")
        if let index, index + 1 < order.count {
            XCTAssertEqual(order[index + 1], .sceneLinear,
                           "the S0 short-circuit assumes geometry is immediately followed by S1")
        } else {
            XCTFail("geometry has no successor in RenderStage.order")
        }
        let full = RenderStage.pipeline(hasMasks: true, hasLocalColor: true, hasHSL: true,
                                        hasPointColor: true, hasGrain: true, hasBW: true,
                                        hasGrade: true, hasDetailFX: true, hasHeal: true,
                                        hasContrast: true, hasDehaze: true, hasSharpen: true)
        let fullGeometry = full.firstIndex(of: .geometry)
        XCTAssertNotNil(fullGeometry)
        if let fullGeometry, fullGeometry + 1 < full.count {
            XCTAssertEqual(full[fullGeometry + 1], .sceneLinear,
                           "no conditional stage may sit between S0 and S1")
        }
    }

    // MARK: - bench (PHOTONS_BENCH=1): stageRuns at the 4.10 Mpx fixture canvas

    /// A 12-step blue drag on a one-byte generic cache budget at 2731×1500, printing S0's run count.
    /// Kept behind `PHOTONS_BENCH=1` so the normal suite stays fast.
    func testBenchStageRunsAt4_1Mpx() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("set PHOTONS_BENCH=1 to print the 4.10 Mpx stage counts")
        }
        let image = rampImage(width: 2731, height: 1500)
        let base = baseDocument()
        let graph = try makeGraph(image)
        let options = RenderOptions(scale: 1, useCache: true, wantsPixels: false)
        if let t = try graph.render(base, options: options).output { graph.recycle(output: t) }
        let geometryAfterWarm = graph.stageRuns[.geometry] ?? 0
        var times: [Double] = []
        for i in 1...12 {
            var doc = base
            doc.color.vibrance = 6 + Double(i) * 1.5
            doc.color.saturation = 4 + Double(i)
            let r = try graph.render(doc, options: options)
            if i >= 2 { times.append(r.trace.gpuMilliseconds) }
            if let t = r.output { graph.recycle(output: t) }
        }
        times.sort()
        let p50 = times[times.count / 2]
        print(String(format: "753 BENCH 2731×1500 budget=1: geometryRuns warm=%d final=%d "
                     + "s1Runs=%d s1Hits=%d p50=%.2f ms",
                     geometryAfterWarm, graph.stageRuns[.geometry] ?? 0,
                     graph.s1Passes, graph.s1Hits, p50))
        XCTAssertEqual(graph.stageRuns[.geometry] ?? 0, geometryAfterWarm,
                       "a 12-step blue drag must not rerun S0 when S1 hits")
        XCTAssertEqual(graph.s1Hits, 12)
    }
}
