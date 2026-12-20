import XCTest
import Metal
import CryptoKit
import PhotonsCore

/// Vignette and legacy edit compatibility. FilmRenderTests covers active grain.
final class EffectsTests: XCTestCase {

    /// 4.10 Mpx — the reference canvas (`1500 × 2731`).
    private static let frameWidth = 1500
    private static let frameHeight = 2731

    /// **The neutral frame's sha, recorded on the build *before* the Effects card existed** (main
    /// `2c0629d`, this machine's GPU, the same `flat()` frame):
    ///
    ///     % ./.build/debug/photonsctl render L1030402.dng --edit Tests/Fixtures/edit-neutral.json \
    ///           --out … --scale 0.25          →  pixels 1fa052b05a298028…   (both builds, byte for byte)
    ///     FLATPROBE 23f2b0da1b1aa0f6…         ← this constant, from a probe test in a worktree at 2c0629d
    ///
    /// It is the reference that makes 「中性零变化」 a *test* rather than a promise between two renders
    /// of the same build: both sides of that comparison would carry the same bug. Pinned as a constant
    /// because the fixture is synthetic and the GPU is this machine's — the same reason
    /// `BwLevelsTests` pins its recorded identity.
    private static let preEffectsNeutralSHA =
        "23f2b0da1b1aa0f65bb1cf9298748769c2ac769b2698b3d46131792cac1f4d06"

    // MARK: - fixtures

    private func makeGraph(_ image: LinearImage, identity: String = "effects-tests") throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        return try RenderGraph(input: RenderInput(image: image, identity: identity))
    }

    /// A flat scene-linear field. `0.18` is a mid grey (sRGB ≈ 0.46), which is where a multiplicative
    /// gain and an additive grain are both easiest to read: the vignette is a pure ratio, and a grain
    /// σ is the standard deviation of the difference against the flat frame.
    private func flat(_ value: Float = 0.18,
                      width: Int = EffectsTests.frameWidth,
                      height: Int = EffectsTests.frameHeight) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        let v = Float16(value)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            rgba[i] = v; rgba[i + 1] = v; rgba[i + 2] = v; rgba[i + 3] = 1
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

    private func renderWithTrace(_ graph: RenderGraph, _ edit: EditModel) throws -> (DisplayImage, RenderTrace) {
        let options = RenderOptions(scale: 1, display: DisplayOptions(headroom: 1),
                                    useCache: false, wantsPixels: true)
        let result = try graph.render(edit, options: options)
        if let t = result.output { graph.recycle(output: t) }
        return (try XCTUnwrap(result.display), result.trace)
    }

    // MARK: - measurement helpers

    /// sRGB code → linear light. The display image is OETF-encoded, so a *luminance* ratio has to undo
    /// it; the code ratio is reported beside it because that is what a histogram shows.
    private func linear(_ code: Double) -> Double {
        code <= 0.04045 ? code / 12.92 : pow((code + 0.055) / 1.055, 2.4)
    }

    private func code(_ image: DisplayImage, _ x: Int, _ y: Int) -> Double {
        Double(image.rgba[(y * image.width + x) * 4])
    }

    /// Mean of a rectangle, both as an sRGB code mean and as the mean of the linearised samples.
    private func patch(_ image: DisplayImage, x0: Int, y0: Int, w: Int, h: Int) -> (code: Double, linear: Double) {
        var sumCode = 0.0
        var sumLinear = 0.0
        var n = 0
        for y in y0..<min(y0 + h, image.height) {
            for x in x0..<min(x0 + w, image.width) {
                let c = code(image, x, y)
                sumCode += c
                sumLinear += linear(c)
                n += 1
            }
        }
        return (sumCode / Double(max(n, 1)), sumLinear / Double(max(n, 1)))
    }

    /// The four corner patches (outer 6 % of each side) and the centre patch (10 %).
    private struct Patches {
        var corners: [(name: String, rect: (Int, Int, Int, Int))]
        var centre: (Int, Int, Int, Int)
    }

    private func patches(_ image: DisplayImage) -> Patches {
        let w = image.width, h = image.height
        let cw = max(8, Int(Double(w) * 0.06))
        let ch = max(8, Int(Double(h) * 0.06))
        return Patches(corners: [
            ("左上", (0, 0, cw, ch)),
            ("右上", (w - cw, 0, cw, ch)),
            ("左下", (0, h - ch, cw, ch)),
            ("右下", (w - cw, h - ch, cw, ch)),
        ], centre: (w / 2 - w / 20, h / 2 - h / 20, w / 10, h / 10))
    }

    /// The document hash the smoke runner uses: the canonical JSON's sha. A document edit must move it.
    private func documentHash(_ model: EditModel) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(model)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 1. 中性：零像素变化

    /// The card must be **additive**: a document that never used it renders exactly the frame the
    /// pre-S3.7 build rendered, and the stage list must not even contain S3.7 — the pass does not run
    /// and then multiply by zero, it is *not encoded* (`RenderStage.pipeline(hasGrain:)`).
    ///
    /// The three spellings of 「no effects」 below are the three ways a second copy of state could
    /// creep in: an untouched document, one whose group was explicitly assigned `.identity`, and one
    /// that went through the encoded/decoded round trip (a model that grows a phantom field on the way
    /// through JSON would show up here as a moved hash).
    func testNeutralDocumentIsByteIdenticalAndNeverRunsS3_7() throws {
        let graph = try makeGraph(flat())
        var untouched = EditModel.neutral

        var reset = untouched
        reset.effects = .identity

        var roundTripped = try JSONDecoder().decode(EditModel.self, from: JSONEncoder().encode(reset))

        let a = try render(graph, untouched)
        let b = try render(graph, reset)
        let c = try render(graph, roundTripped)

        XCTAssertEqual(a.sha256(), b.sha256(), "显式写回 .identity 也必须零像素变化")
        XCTAssertEqual(a.sha256(), c.sha256(), "过一趟 JSON 也不能变")
        // …and against the **pre-card build's** recorded frame: the one comparison that catches a pass
        // that runs at amount 0 and moves pixels anyway (both sides above would agree on that bug).
        XCTAssertEqual(a.sha256(), Self.preEffectsNeutralSHA,
                       "中性帧必须与加卡之前的构建逐字节相同（sha 是那个构建记录的）")

        // The stage list is the pre-S3.7 list, exactly: seven passes, no S3.7.
        let links = RenderKeyChain.links(identity: "effects-tests",
                                         sourceSize: ImageSize(width: a.width, height: a.height),
                                         canvas: ImageSize(width: a.width, height: a.height),
                                         content: ImageSize(width: a.width, height: a.height),
                                         edit: untouched,
                                         display: DisplayOptions(headroom: 1))
        XCTAssertNil(links.grain, "没有颗粒就没有 S3.7 链接 —— 不是「链接了但乘 0」")
        // 314: 锐化's resting amount is 50, so a resting document visits S2.9 as well (483 moved it
        // before the mask stages) — the seven M1 stages plus the sharpen pass, and no grain (the
        // subject of this file).
        XCTAssertEqual(links.pipeline, StageChainShape.resting())
        XCTAssertEqual(links.pipeline.count, 8, "314: the resting document visits S2.9")

        let (_, trace) = try renderWithTrace(graph, untouched)
        XCTAssertFalse(trace.executed.contains(.grain), "中性帧不许编码 S3.7")
        print("NEUTRAL · sha \(a.sha256().prefix(16))… · stages \(links.pipeline.count) · "
              + "grain stage \(trace.executed.contains(.grain))")

        // …and it *is* additive: the same document with the card's numbers set to their neutral still
        // renders those bytes (the only reason to write them is that they are the defaults).
        untouched = reset
        XCTAssertEqual(untouched.effects, EffectsGroup.identity)
    }

    // MARK: - 2. 暗角：四角 ≥ 25 %，中心 < 2 %

    /// 强度 50 and 100, negative (darkening). Measured on a flat field, so the ratio of a patch's
    /// **linear** luminance to the neutral frame's same patch *is* the kernel's mean gain there.
    ///
    /// The centre is asserted at `< 2 %` on both measures, which is the acceptance's stronger reading:
    /// `dist = 0` at the middle means `t = 0`, so the gain is exactly 1 and the only thing left is the
    /// 16-bit storage round trip.
    func testVignetteCornersLoseAtLeastAQuarterAndTheCentreBarelyMoves() throws {
        let graph = try makeGraph(flat())
        let neutral = try render(graph, .neutral)
        let p = patches(neutral)

        struct Row { let amount: Double; let corners: [Double]; let centreLinear: Double; let centreCode: Double }

        var rows: [Row] = []
        for amount in [-50.0, -100.0] {
            var edit = EditModel.neutral
            edit.effects.vignetteAmount = amount
            let frame = try render(graph, edit)

            let corners = p.corners.map { c -> Double in
                let before = patch(neutral, x0: c.rect.0, y0: c.rect.1, w: c.rect.2, h: c.rect.3)
                let after = patch(frame, x0: c.rect.0, y0: c.rect.1, w: c.rect.2, h: c.rect.3)
                return 1 - after.linear / before.linear
            }
            let b = p.centre
            let before = patch(neutral, x0: b.0, y0: b.1, w: b.2, h: b.3)
            let after = patch(frame, x0: b.0, y0: b.1, w: b.2, h: b.3)
            rows.append(Row(amount: amount, corners: corners,
                            centreLinear: 1 - after.linear / before.linear,
                            centreCode: 1 - after.code / before.code))

            for (i, c) in p.corners.enumerated() {
                XCTAssertGreaterThanOrEqual(corners[i], 0.25,
                    "强度 \(Int(amount)) 的\(c.name)只降了 \(String(format: "%.1f", corners[i] * 100))%")
            }
            XCTAssertLessThan(abs(rows.last!.centreLinear), 0.02,
                              "中性中心必须 < 2 %（实测 \(String(format: "%.3f", rows.last!.centreLinear * 100))%）")
            XCTAssertLessThan(abs(rows.last!.centreCode), 0.02,
                              "中心按 sRGB 码值也必须 < 2 %（实测 \(String(format: "%.3f", rows.last!.centreCode * 100))%）")
        }

        for r in rows {
            print(String(format: "VIGNETTE %3.0f · 四角 %@ · 中心 linear %.2f%% / code %.2f%%",
                         r.amount,
                         r.corners.map { String(format: "%.1f%%", $0 * 100) }.joined(separator: " "),
                         r.centreLinear * 100, r.centreCode * 100))
        }
    }

    /// 中点 moves the dark ring, and the ring lands where `s3_vignette.metal` says it must.
    ///
    /// 134: radius is `|px| / (0.5·hypot(W, H))`, so the 50 %-of-amount ring is exactly at
    /// `dist = inner = mid/100`. On a **3:2 landscape** frame (1500×1000) the corner has `dist = 1`
    /// and every midpoint's ring lies inside the frame. The test *scans* the centre row for that ring
    /// instead of trusting the formula: it walks inwards and reports the first pixel where the gain
    /// crossed half of `amount`.
    func testVignetteMidpointMovesTheDarkRingToItsPredictedPixel() throws {
        let graph = try makeGraph(flat(width: 1500, height: 1000))
        let neutral = try render(graph, .neutral)
        let w = neutral.width, h = neutral.height
        let y = h / 2

        struct Ring { let midpoint: Double; let measured: Int; let predicted: Double }
        var rings: [Ring] = []

        for midpoint in [25.0, 50.0, 75.0] {
            var edit = EditModel.neutral
            edit.effects.vignetteAmount = -100          // gain 0 at the corner, 1 in the middle
            edit.effects.vignetteMidpoint = midpoint
            edit.effects.vignetteFeather = 50
            let frame = try render(graph, edit)

            // Half of the travel: the pixel where linear gain dropped to 0.5.
            var measured = 0
            for x in 0..<(w / 2) {
                let g = linear(code(frame, x, y)) / max(linear(code(neutral, x, y)), 1e-9)
                if g >= 0.5 { measured = x; break }
            }
            // Same arithmetic as the kernel: `norm` half the diagonal, and the row is half a pixel
            // off the exact centre (`y + 0.5 − h/2`), so solve for x on the ring.
            let inner = midpoint / 100.0
            let norm = 0.5 * hypot(Double(w), Double(h))
            let dy = Double(y) + 0.5 - Double(h) / 2
            let predicted = Double(w) / 2 - 0.5
                - (pow(inner * norm, 2) - dy * dy).squareRoot()
            rings.append(Ring(midpoint: midpoint, measured: measured, predicted: predicted))

            XCTAssertEqual(Double(measured), predicted, accuracy: 6,
                           "中点 \(Int(midpoint))：暗环应在 x ≈ \(Int(predicted))，实测 \(measured)")
        }
        // A higher midpoint starts the falloff further out, so the 50 % ring moves **towards the
        // edge** — its distance from the centre shrinks. (Measured left-to-right from x = 0: the ring
        // walks *left*, towards the border, as the midpoint rises.)
        XCTAssertGreaterThan(rings[0].measured, rings[1].measured)
        XCTAssertGreaterThan(rings[1].measured, rings[2].measured)

        for r in rings {
            print(String(format: "VIGNETTE RING · 中点 %2.0f → 50%% 环 x = %d px（预测 %.0f，中心行 y = %d，宽 %d）",
                         r.midpoint, r.measured, r.predicted, y, w))
        }
    }

    /// 用户 2026-10-29：**暗角拉到底是一个椭圆，显然错误 —— 暗角要按圆形来。**
    ///
    /// 134：轮廓只有一个度量 `|px| / (0.5·hypot(W,H))`，所以四个轴向等像素半径的增益必须相同，
    /// 对角线上 `r = 0.6·norm` 与轴上同半径也相同。**反面**：旧的 `max(|dx|,|dy|)` 口径下，
    /// 长边中点 `r = 0.832` 会先于同半径的对角点变暗；现在两者同为 `0.832`，所以必须相等。
    func testTheVignetteContourIsACircleNotAnEllipse() throws {
        // Odd 3:2 so the centre is a pixel centre: every probe below then sits on an exact integer
        // pixel offset, and two probes at the same pixel radius need no sub-pixel reconstruction
        // (whose Float16 readback error is ~1e-3, larger than the 1e-4 being asserted).
        let w = 1501, h = 1001
        let graph = try makeGraph(flat(width: w, height: h))
        // 329 — 锐化 at 0: this test compares the **vignette's** gain at four equal-pixel-radius
        // probes to 1e-4, and S3.10 (resting 50 since 314) is a lattice pass on a 0.5-px grid — on
        // this odd-sized canvas its 2 × 2 cells are not symmetric about the centre, which alone is a
        // 1e-3 asymmetry in the gain (measured 0.90729 vs 0.90836). The contour's symmetry is the
        // claim; the sharpener's half-pixel phase is not.
        var flatDoc = EditModel.neutral
        flatDoc.sharpen = SharpenGroup(amount: 0)
        let neutral = try render(graph, flatDoc)
        XCTAssertGreaterThan(abs(w - h), 100, "这条测试需要一个明确的非正方形帧")

        var edit = flatDoc
        edit.effects.vignetteAmount = -50
        edit.effects.vignetteMidpoint = 50
        edit.effects.vignetteFeather = 50
        let frame = try render(graph, edit)

        func gain(_ x: Int, _ y: Int) -> Double {
            linear(code(frame, x, y)) / max(linear(code(neutral, x, y)), 1e-9)
        }
        let cx = w / 2, cy = h / 2

        // ① Four directions, the same pixel radius: a circle gives identical gains.
        let r = 400
        let plusX = gain(cx + r, cy), minusX = gain(cx - r, cy)
        let plusY = gain(cx, cy + r), minusY = gain(cx, cy - r)
        print(String(format: "VIGNETTE CIRCLE · r=%d px · +x %.6f −x %.6f +y %.6f −y %.6f",
                     r, plusX, minusX, plusY, minusY))
        for (name, value) in [("+x", plusX), ("−x", minusX), ("+y", plusY), ("−y", minusY)] {
            XCTAssertEqual(value, plusX, accuracy: 1e-4, "同半径 \(name) 的增益与 +x 不一致")
        }

        // ② Off-axis at the same radius. 3-4-5 integer points keep the probe on pixel centres:
        //    (324, 432) has r = 540 px ≈ 0.6·norm, and (600, 450) has r = 750 px = the 3:2
        //    long-edge midpoint (0.832·norm). A circle gives the axis point's gain at both; the old
        //    max(|dx|,|dy|) norm made the long-edge midpoint darken before the off-axis point.
        func equalRadiusProbe(_ axis: Int, _ dx: Int, _ dy: Int, _ label: String) -> Double {
            XCTAssertEqual(dx * dx + dy * dy, axis * axis, "\(label): the probes are not one radius")
            let onAxis = gain(cx + axis, cy)
            let offAxis = gain(cx + dx, cy + dy)
            let norm = 0.5 * hypot(Double(w), Double(h))
            print(String(format: "VIGNETTE CIRCLE · %@ r=%d px (%.3f·norm) · 轴上 %.6f · 斜向 %.6f",
                         label, axis, Double(axis) / norm, onAxis, offAxis))
            XCTAssertEqual(onAxis, offAxis, accuracy: 1e-4,
                           "\(label): 同半径的轴上点与斜向点增益不同 —— 轮廓不是圆")
            return onAxis
        }
        _ = equalRadiusProbe(540, 324, 432, "r ≈ 0.6·norm")
        _ = equalRadiusProbe(750, 600, 450, "长边中点 r = 0.832·norm")

        // …and it is not a circle by accident at the centre: the corner must be darker than the edge.
        XCTAssertLessThan(gain(w - 2, h - 2), plusX, "角点应比边上更暗")
    }

    /// 134 §4.2 — 中点 100 puts the falloff's start at the **corner** on a 3:2 frame: the centre and
    /// the long-edge midpoint (`r = 1.5/1.803 = 0.832`) are untouched, the corner is not. 中点 0
    /// darkens the whole frame, centre included (this is the new meaning; the old `inner = 0.25`).
    func testVignetteMidpointReachesTheCorner() throws {
        let w = 1500, h = 1000
        let graph = try makeGraph(flat(width: w, height: h))
        let neutral = try render(graph, .neutral)
        let norm = 0.5 * hypot(Double(w), Double(h))

        func gain(_ frame: DisplayImage, _ x: Int, _ y: Int) -> Double {
            linear(code(frame, x, y)) / max(linear(code(neutral, x, y)), 1e-9)
        }

        var atCorner = EditModel.neutral
        atCorner.effects.vignetteAmount = -100
        atCorner.effects.vignetteMidpoint = 100
        let corner = try render(graph, atCorner)

        let centre = gain(corner, w / 2, h / 2)
        // Long-edge midpoint: x = 0.5 (the first pixel column), y = h/2 → r = 749.5 / 901.4 = 0.8315.
        let edgeMid = gain(corner, 0, h / 2)
        let cornerPixel = gain(corner, 0, 0)
        print(String(format: "VIGNETTE CORNER · norm %.1f px · 中心 %.6f · 长边中点(r=%.3f) %.6f · 角点 %.4f",
                     norm, centre, 1.5 / 1.8027756377, edgeMid, cornerPixel))
        XCTAssertEqual(centre, 1.0, accuracy: 1e-4, "中点 100 的中心必须不受影响")
        XCTAssertEqual(edgeMid, 1.0, accuracy: 1e-3, "中点 100 的长边中点必须不受影响")
        XCTAssertLessThan(cornerPixel, 0.99, "中点 100 必须已经压到角点")

        var atCentre = EditModel.neutral
        atCentre.effects.vignetteAmount = -100
        atCentre.effects.vignetteMidpoint = 0
        let whole = try render(graph, atCentre)
        let centreAtZero = gain(whole, w / 2, h / 2)
        print(String(format: "VIGNETTE MIDPOINT 0 · 中心 gain %.4f", centreAtZero))
        XCTAssertLessThanOrEqual(centreAtZero, 0.99, "中点 0 必须全画面压暗（中心也变暗）")
    }

    /// 134 §4.3 — an old blob that still carries the removed 圆度 key decodes (unknown keys are
    /// ignored) and renders **byte for byte** like the same edit without it: both are the pure-circle
    /// model.
    func testAnOldDocumentWithRoundnessStillDecodesAndRendersThePureCircle() throws {
        var edit = EditModel.neutral
        edit.effects.vignetteAmount = -60
        edit.effects.vignetteMidpoint = 70
        edit.effects.vignetteFeather = 40

        var json = String(decoding: try JSONEncoder().encode(edit), as: UTF8.self)
        let anchor = "\"vignetteFeather\":40"
        XCTAssertTrue(json.contains(anchor), "encoded effects changed shape: \(json)")
        let removedKey = "vignette" + "Roundness"      // split so the deleted field stays deleted
        json = json.replacingOccurrences(of: anchor, with: anchor + ",\"\(removedKey)\":40")
        let old = try JSONDecoder().decode(EditModel.self, from: Data(json.utf8))

        let graph = try makeGraph(flat(width: 300, height: 200))
        let a = try render(graph, edit)
        let b = try render(graph, old)
        print("VIGNETTE OLD BLOB · roundness 40 decodes · sha \(a.sha256().prefix(12))… == \(b.sha256().prefix(12))…")
        XCTAssertEqual(a.sha256(), b.sha256(), "带旧圆度字段的文档必须与纯圆模型逐字节相同")
    }

    func testLegacyGrainRoundTripsWithoutASecondPassWithOrWithoutFilm() throws {
        let graph = try makeGraph(flat(width: 300, height: 200))
        for film in [FilmSettings.identity, FilmSettings(stock: .portra400, grain: true)] {
            let clean = EditModel(film: film)
            var old = clean
            old.effects.grain = 100
            old.effects.grainSize = 85
            old.effects.grainRoughness = 70
            old.effects.grainSeed = 73
            let restored = try JSONDecoder().decode(EditModel.self, from: JSONEncoder().encode(old))
            XCTAssertEqual(restored.effects, old.effects)
            XCTAssertFalse(restored.renderStages.contains(.grain))
            XCTAssertEqual(restored.renderInputs.key, clean.renderInputs.key)
            XCTAssertEqual(try render(graph, restored).rgba, try render(graph, clean).rgba)
            XCTAssertEqual(EditSnapshot.capture(restored).applied(to: .neutral).effects, .identity)
        }
        let oldPreset = Data(#"{"effects":{"grain":100,"dehaze":20}}"#.utf8)
        let pasted = try JSONDecoder().decode(EditSnapshot.self, from: oldPreset).applied(to: .neutral)
        XCTAssertEqual(pasted.effects.grain, 0)
        XCTAssertEqual(pasted.effects.dehaze, 20)
    }

    // MARK: - 5. 开销

    /// One 4.10 Mpx frame, cache off (a complete S0→S4 chain every iteration), **no CPU readback**:
    /// `wantsPixels: false` is the on-screen path, and it is the only honest way to time the passes —
    /// with the readback on, the same frame measures **1033 ms** and the 32 MB conversion to
    /// `DisplayImage` is 99 % of it (`trace`'s own gpu 20.0 ms vs 1033 ms wall). What is compared is
    /// therefore neutral → 暗角 → 颗粒 → both, so a delta is attributable to a pass and not to the
    /// machine: p50 of 15 frames after 3 warm-ups.
    func testOneFrameWithVignetteAndGrainCostsWhatTheBudgetAllows() throws {
        let graph = try makeGraph(flat())

        var vignetteOnly = EditModel.neutral
        vignetteOnly.effects.vignetteAmount = -50
        let grainOnly = EditModel(film: .init(stock: .portra400, grain: true))
        var both = grainOnly
        both.effects.vignetteAmount = -50

        func median(_ edit: EditModel) throws -> Double {
            let options = RenderOptions(scale: 1, display: DisplayOptions(headroom: 1),
                                        useCache: false, wantsPixels: false)
            func once() throws -> Double {
                let start = Date()
                let result = try graph.render(edit, options: options)
                let ms = Date().timeIntervalSince(start) * 1000
                if let t = result.output { graph.recycle(output: t) }
                return ms
            }
            for _ in 0..<3 { _ = try once() }
            var samples: [Double] = []
            for _ in 0..<15 { samples.append(try once()) }
            samples.sort()
            return samples[samples.count / 2]
        }

        let neutral = try median(.neutral)
        let vig = try median(vignetteOnly)
        let grain = try median(grainOnly)
        let bothMs = try median(both)

        // The budget is the mask suite's (p95 ≤ 16.7 ms at 4.1 Mpx for a three-mask frame); these are
        // single full-screen passes, so the ceiling is generous on purpose — it catches a pass that
        // became a neighbourhood operator or fell off the fast path, not silicon speed.
        XCTAssertLessThan(bothMs, 66.0, "4.10 Mpx 暗角+颗粒 p50 \(bothMs) ms —— 超出预算的 4 倍")
        print(String(format: "COST · %d×%d (%.2f Mpx), cache off, no readback · p50 neutral %.2f · 暗角 %.2f · 颗粒 %.2f · 两者 %.2f ms",
                     EffectsTests.frameWidth, EffectsTests.frameHeight,
                     Double(EffectsTests.frameWidth * EffectsTests.frameHeight) / 1e6,
                     neutral, vig, grain, bothMs))
        print(String(format: "COST DELTA · 暗角 %+.2f ms · 颗粒 %+.2f ms · 两者 %+.2f ms（相对中性帧）",
                     vig - neutral, grain - neutral, bothMs - neutral))
    }

    // MARK: - 6. 文档 / 历史 / 解码次数

    /// One parameter write = one document change, and **no decode**: `decodeInputs` is the machine form
    /// of 「要不要重新 develop」, so an unchanged key is 「解码次数 +0」 with no counter to trust.
    func testEveryEffectsNumberMovesTheDocumentHashAndNoneMovesTheDecodeKey() throws {
        let edits: [(String, (inout EditModel) -> Void)] = [
            ("暗角", { $0.effects.vignetteAmount = -30 }),
            ("暗角中点", { $0.effects.vignetteMidpoint = 40 }),
            ("暗角羽化", { $0.effects.vignetteFeather = 60 }),
            ("颗粒数量", { $0.effects.grain = 20 }),
            ("颗粒大小", { $0.effects.grainSize = 60 }),
            ("颗粒粗糙度", { $0.effects.grainRoughness = 70 }),
            ("种子", { $0.effects.grainSeed = 12 }),
        ]

        let base = EditModel.neutral
        let baseHash = documentHash(base)
        var previous = baseHash
        for (label, apply) in edits {
            var edit = base
            apply(&edit)
            let hash = documentHash(edit)
            XCTAssertNotEqual(hash, previous, "「\(label)」必须移动 documentHash")
            previous = hash
            XCTAssertEqual(edit.decodeKey, base.decodeKey, "「\(label)」不是解码输入：不许重新 develop")
            // …and the dirty set is the stage that reads it, not the whole graph.
            let stages = edit.changedStages(from: base)
            XCTAssertFalse(stages.isEmpty, "「\(label)」必须标脏")
            XCTAssertTrue(stages.contains(label.hasPrefix("暗角") ? .vignette : .grain),
                          "「\(label)」标脏的必须是它自己那一段（\(stages.map(\.short))）")
        }
        print("DOC · documentHash \(baseHash.prefix(12))… → \(previous.prefix(12))… · 8 次修改，"
              + "decodeKey 未动（\(base.decodeKey)）")
    }

    /// The grain stage's key material names the seed as the **integer the kernel hashes**, so a
    /// document holding 3.7 and one holding 4 are the same grain and must share a cache entry.
    func testTheSeedIsKeyedAsTheIntegerTheKernelHashes() {
        var a = EditModel.neutral
        a.effects.grain = 20
        a.effects.grainSeed = 4
        var b = a
        b.effects.grainSeed = 3.7

        XCTAssertEqual(a.effects.grainSeedValue, 4)
        XCTAssertEqual(b.effects.grainSeedValue, 4, "3.7 与 4 是同一份噪声")
        XCTAssertEqual(a.keyMaterial(.grain), b.keyMaterial(.grain),
                       "键里写的必须是核实际哈希的那个整数")
    }

    func testStageListFollowsTheValues() {
        XCTAssertEqual(EditModel.neutral.effects.hasGrain, false)
        XCTAssertFalse(RenderStage.pipeline(hasMasks: false).contains(.grain))
        XCTAssertTrue(RenderStage.pipeline(hasMasks: false, hasGrain: true).contains(.grain))
        XCTAssertEqual(RenderStage.pipeline(hasMasks: false, hasGrain: true).count, 8)

        var vignetteOnly = EditModel.neutral
        vignetteOnly.effects.vignetteAmount = -20
        XCTAssertEqual(vignetteOnly.changedStages(from: .neutral), [.vignette])
        XCTAssertFalse(vignetteOnly.hasGrain)

        var grainOnly = EditModel.neutral
        grainOnly.effects.grain = 1
        XCTAssertEqual(grainOnly.changedStages(from: .neutral), [.grain])
        XCTAssertFalse(grainOnly.hasGrain)
        XCTAssertEqual(grainOnly.renderInputs.key, EditModel.neutral.renderInputs.key)

        // S3.7 runs after S3c and before S4 — the order is the array, so it is checkable.
        let order = RenderStage.order
        XCTAssertLessThan(order.firstIndex(of: .vignette)!,
                          order.firstIndex(of: .grain)!)
        XCTAssertLessThan(order.firstIndex(of: .grain)!,
                          order.firstIndex(of: .display)!)
    }
}
