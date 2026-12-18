import XCTest
import PhotonsCore
import Metal

/// 756 — when the composite resume misses (a late-stage edit), the key chain is still a hash chain:
/// the deepest stage whose own cache entry matches already embodies every upstream stage. The
/// pre-scan resumes after that boundary, skips the hit prefix, and returns the cold render's pixels.
final class Opt756DeepResumeTests: XCTestCase {

    // MARK: - fixtures

    private let canvas = ImageSize(width: 256, height: 192)
    private var canvasBytes: Int { canvas.width * canvas.height * 8 }

    private func rampImage() -> LinearImage {
        let width = canvas.width, height = canvas.height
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

    private func makeGraph(_ image: LinearImage, identity: String = "756-deep-resume",
                           budget: Int) throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        return try RenderGraph(input: RenderInput(image: image, identity: identity),
                               cacheBudgetBytes: budget)
    }

    private func baseDocument(hasMask: Bool) -> EditModel {
        var e = EditModel.neutral
        e.light.exposure = 0.4
        e.light.contrast = 18
        e.light.highlights = -30
        e.light.shadows = 25
        e.curve.white = [CurvePoint(0, 0), CurvePoint(0.25, 0.2),
                         CurvePoint(0.6, 0.62), CurvePoint(1, 1)]
        e.color.vibrance = 15
        e.color.saturation = 5
        e.effects.vignetteAmount = -20
        if hasMask {
            e.masks = [Mask(id: "m-756", name: "756", feather: 0.05, refine: 0,
                            components: [MaskComponent(
                                id: "c1", op: .add, invert: false, feather: 0.4,
                                shape: .radialGradient(RadialGradientShape(
                                    center: NormalizedPoint(0.5, 0.5),
                                    radius: NormalizedPoint(0.22, 0.22))))],
                            adjustments: LocalAdjustments(exposure: 0.3))]
        }
        return e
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

    private func coldHash(_ image: LinearImage, _ edit: EditModel, budget: Int) throws -> String {
        let reference = try makeGraph(image, identity: "756-cold", budget: budget)
        return try display(try render(reference, edit, useCache: false)).sha256()
    }

    // MARK: - ① deepest generic boundary: a colour edit (the last generic stage) executes only color + display

    func testDownstreamEditResumesAtDeepestGenericBoundary() throws {
        let image = rampImage()
        let doc = baseDocument(hasMask: false)
        // Two canvas entries: after the warm frame the last two generic entries (contrast, color)
        // survive, so the deepest unchanged boundary is `contrast`.
        let graph = try makeGraph(image, budget: canvasBytes * 2)
        let warm = try render(graph, doc)
        let warmStages = warm.trace.executed
        XCTAssertTrue(warmStages.contains(.color), "the fixture must reach S3 color")
        XCTAssertTrue(warmStages.contains(.contrast), "the fixture must reach S2.5 contrast")
        XCTAssertGreaterThanOrEqual(warmStages.count, 8, "the fixture must be an 8+ stage document")
        XCTAssertEqual(graph.cacheEntryCount, 2, "the tiny budget must keep two canvas entries")

        let runsBefore = graph.stageRuns
        let warmHash = try display(warm).sha256()

        // `color` is the last generic stage before display, so its composite entry is the one that
        // misses while the surviving upstream `contrast` entry hits.
        var changed = doc
        changed.color.saturation += 8
        let cached = try render(graph, changed)
        print("756 COUNTS generic-boundary: warmStages=\(warmStages.map(\.short)) "
              + "edited=\(cached.trace.executed.map(\.short)) "
              + "skipped=\(cached.trace.skipped.map(\.short))")

        XCTAssertEqual(cached.trace.executed, [.color, .display],
                       "a colour edit must resume after the surviving contrast boundary")
        for stage in [RenderStage.geometry, .sceneLinear, .sharpen, .curve,
                      .vignette, .toneMap, .contrast] {
            XCTAssertFalse(cached.trace.executed.contains(stage),
                           "\(stage.short) is upstream of the boundary and must not execute")
            XCTAssertTrue(cached.trace.skipped.contains(stage),
                          "\(stage.short) must be recorded skipped, like a composite resume")
            XCTAssertEqual(graph.stageRuns[stage] ?? 0, runsBefore[stage] ?? 0,
                           "\(stage.short)'s stageRuns must not move")
        }
        XCTAssertEqual(graph.stageRuns[.color] ?? 0, (runsBefore[.color] ?? 0) + 1)
        XCTAssertEqual(try display(cached).sha256(), try coldHash(image, changed, budget: canvasBytes * 2),
                       "resumed frame differs from a cold render")
        XCTAssertNotEqual(try display(cached).sha256(), warmHash,
                          "the edit must actually change the picture")
    }

    // MARK: - ② one-byte budget: resume from the dedicated local stage, atlas intact

    func testOneByteBudgetResumesFromLocalSlotAndSkipsUpstream() throws {
        let image = rampImage()
        let doc = baseDocument(hasMask: true)
        let graph = try makeGraph(image, budget: 1)
        let warm = try render(graph, doc)
        let warmStages = warm.trace.executed
        XCTAssertTrue(warmStages.contains(.maskAtlas))
        XCTAssertTrue(warmStages.contains(.localApply))
        XCTAssertTrue(warmStages.contains(.vignette))
        XCTAssertGreaterThanOrEqual(warmStages.count, 10)
        XCTAssertEqual(graph.cacheEntryCount, 1, "one byte leaves only the newest generic entry")

        let runsBefore = graph.stageRuns
        var changed = doc
        changed.effects.vignetteAmount = -45
        let cached = try render(graph, changed)
        print("756 COUNTS one-byte-local: warmStages=\(warmStages.map(\.short)) "
              + "edited=\(cached.trace.executed.map(\.short)) "
              + "skipped=\(cached.trace.skipped.map(\.short))")

        // The generic cache holds only the stale vignette, so the deepest valid boundary is the
        // dedicated local slot; everything at or above it is skipped, and the suffix re-runs.
        XCTAssertFalse(cached.trace.executed.contains(.geometry))
        XCTAssertFalse(cached.trace.executed.contains(.sceneLinear))
        XCTAssertFalse(cached.trace.executed.contains(.sharpen))
        XCTAssertFalse(cached.trace.executed.contains(.maskAtlas))
        XCTAssertFalse(cached.trace.executed.contains(.localApply))
        XCTAssertTrue(cached.trace.executed.contains(.vignette))
        XCTAssertTrue(cached.trace.executed.contains(.display))
        for stage in [RenderStage.geometry, .sceneLinear, .sharpen, .maskAtlas, .localApply] {
            XCTAssertTrue(cached.trace.skipped.contains(stage),
                          "\(stage.short) must be skipped by the resume")
            XCTAssertEqual(graph.stageRuns[stage] ?? 0, runsBefore[stage] ?? 0,
                           "\(stage.short)'s stageRuns must not move")
        }
        let localPlan = try XCTUnwrap(cached.maskReport?.localPlan)
        XCTAssertEqual(localPlan.pixelCount, 0, "a local boundary hit records the empty hit plan")
        XCTAssertTrue(localPlan.tiles.isEmpty)
        XCTAssertEqual(try display(cached).sha256(), try coldHash(image, changed, budget: 1),
                       "resumed masked frame differs from a cold render")
    }

    // MARK: - ③ reverse: an upstream edit must re-run from the changed stage

    func testUpstreamEditsBreakTheBoundaryAndMatchCold() throws {
        let image = rampImage()
        let doc = baseDocument(hasMask: false)
        let graph = try makeGraph(image, budget: canvasBytes * 2)
        let warm = try render(graph, doc)
        XCTAssertGreaterThanOrEqual(warm.trace.executed.count, 8)

        // S1 input change: s1Key moves, so no boundary above S0 matches and every stage runs.
        let runsBefore = graph.stageRuns
        var exposureChanged = doc
        exposureChanged.light.exposure += 0.2
        let cachedExposure = try render(graph, exposureChanged)
        print("756 COUNTS upstream-exposure: edited=\(cachedExposure.trace.executed.map(\.short)) "
              + "skipped=\(cachedExposure.trace.skipped.map(\.short))")
        XCTAssertEqual(cachedExposure.trace.executed, warm.trace.executed,
                       "an S1 input change must invalidate every downstream cache boundary")
        for stage in warm.trace.executed {
            XCTAssertEqual(graph.stageRuns[stage] ?? 0, (runsBefore[stage] ?? 0) + 1,
                           "\(stage.short) must run once for an S1 input change")
        }
        XCTAssertEqual(try display(cachedExposure).sha256(),
                       try coldHash(image, exposureChanged, budget: canvasBytes * 2),
                       "re-run frame after an S1 input edit differs from a cold render")

        // S3 colour change: use a fresh warm graph so the only move is color; S1 still hits, the
        // changed stage and display run, and everything above it stays cached.
        let colorGraph = try makeGraph(image, budget: canvasBytes * 2)
        _ = try render(colorGraph, doc)
        let runsBeforeColor = colorGraph.stageRuns
        var colorChanged = doc
        colorChanged.color.saturation += 8
        let cachedColor = try render(colorGraph, colorChanged)
        print("756 COUNTS upstream-color: edited=\(cachedColor.trace.executed.map(\.short)) "
              + "skipped=\(cachedColor.trace.skipped.map(\.short))")
        XCTAssertTrue(cachedColor.trace.executed.contains(.color),
                      "the changed S3 color stage must execute")
        XCTAssertTrue(cachedColor.trace.executed.contains(.display),
                      "display runs after the changed colour stage")
        XCTAssertFalse(cachedColor.trace.executed.contains(.sceneLinear),
                       "S1's slot is still valid for a colour-only edit")
        for stage in [RenderStage.color, .display] {
            XCTAssertEqual(colorGraph.stageRuns[stage] ?? 0, (runsBeforeColor[stage] ?? 0) + 1,
                           "\(stage.short) must run once for the colour edit")
        }
        for stage in [RenderStage.geometry, .sceneLinear, .sharpen, .curve,
                      .vignette, .toneMap, .contrast] {
            XCTAssertEqual(colorGraph.stageRuns[stage] ?? 0, runsBeforeColor[stage] ?? 0,
                           "\(stage.short) must stay cached for the colour edit")
        }
        XCTAssertEqual(try display(cachedColor).sha256(),
                       try coldHash(image, colorChanged, budget: canvasBytes * 2),
                       "re-run frame after an S3 colour edit differs from a cold render")
    }

    // MARK: - ④ showMask without an atlas must not resume past the atlas

    func testShowMaskIDWithoutAtlasDoesNotResumePastAtlas() throws {
        let image = rampImage()
        let doc = baseDocument(hasMask: true)
        let graph = try makeGraph(image, budget: 1)
        _ = try render(graph, doc)

        // A maskless frame clears `atlasCache` (`table == nil`) while the dedicated local slot still
        // holds the old frame's local output. Returning to the masked document with `showMaskID`
        // set must rebuild the atlas instead of resuming straight to the local slot.
        var maskless = doc
        maskless.masks = []
        _ = try render(graph, maskless)

        var shown = doc
        shown.showMaskID = "m-756"
        let cached = try render(graph, shown)
        print("756 COUNTS showMask-no-atlas: edited=\(cached.trace.executed.map(\.short)) "
              + "showsMask=\(cached.showsMask) reportID=\(cached.maskReport?.showMaskID ?? "nil")")
        XCTAssertTrue(cached.trace.executed.contains(.maskAtlas),
                      "a missing atlas must force the normal walk to rebuild it")
        XCTAssertTrue(cached.showsMask, "showMask must paint after the atlas is rebuilt")
        XCTAssertEqual(cached.maskReport?.showMaskID, "m-756")
        XCTAssertEqual(try display(cached).sha256(), try coldHash(image, shown, budget: 1),
                       "overlay frame differs from a cold render")
    }
}
