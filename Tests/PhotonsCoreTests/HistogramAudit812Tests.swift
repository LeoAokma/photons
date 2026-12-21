import XCTest
import Metal
@testable import PhotonsCore

/// 812 — F80/F81/F82/F83:
///
///   · F80: the linear histogram path keeps `belowZero` (a sentinel is not a black bin-0 sample) and
///     `total == sampleCount`;
///   · F81: `measureHistogram` excludes the `000000` corners outside the photograph's quad;
///   · F82: `clippedFraction(atOrAbove:)` at the measurement's own headroom is the stored
///     `clippedScreen`, not a whole-bin overestimate;
///   · F83: the sample lattice's `−65504` sentinel is not a readable pointer pixel.
final class HistogramAudit812Tests: XCTestCase {

    private let source = ImageSize(width: 1200, height: 800)

    // MARK: - fixtures

    private func makeGraph(_ image: LinearImage, identity: String = "histogram-audit-812")
        throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        return try RenderGraph(input: RenderInput(image: image, identity: identity))
    }

    private func builder(_ body: (Int, Int) -> (Float16, Float16, Float16, Float16)) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: source.width * source.height * 4)
        for y in 0..<source.height {
            for x in 0..<source.width {
                let (r, g, b, a) = body(x, y)
                let o = (y * source.width + x) * 4
                rgba[o] = r; rgba[o + 1] = g; rgba[o + 2] = b; rgba[o + 3] = a
            }
        }
        return LinearImage(width: source.width, height: source.height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic")
    }

    /// A uniform grey photograph with a pure-black block: its photograph's own black is bin 0,
    /// and the rotated/keystoned document canvas additionally opens `000000` corners outside it.
    private func greyWithBlackBlock() -> LinearImage {
        builder { x, y in
            if x >= 420 && x < 620 && y >= 280 && y < 480 { return (0, 0, 0, 1) }
            return (Float16(0.18), Float16(0.18), Float16(0.18), 1)
        }
    }

    /// Uniform grey photograph: the only black in a rotated export is the matte outside the quad.
    private func uniformGrey(_ value: Float = 0.18) -> LinearImage {
        let v = Float16(value)
        return builder { _, _ in (v, v, v, 1) }
    }

    /// Left half just below the SDR ceiling threshold (in code bin 255), right half above it:
    /// the stored `clippedScreen` is ~1/2 while the whole-bin derivation counts both halves.
    private func halfBelowCeiling() -> LinearImage {
        builder { x, _ in
            let v = x < source.width / 2 ? Float16(0.995) : Float16(1.2)
            return (v, v, v, 1)
        }
    }

    private func document(_ degrees: Double, _ vertical: Double = 0) -> EditModel {
        var edit = EditModel.neutral
        edit.geometry.rotationDegrees = degrees
        edit.geometry.perspectiveVertical = vertical
        return edit
    }

    private func documentCanvas(_ edit: EditModel) -> ImageSize {
        CropGeometry(geometry: edit.geometry, source: source).canvas(.document)
    }

    /// The sample-grid path with the document canvas (372's fixture geometry).
    private func renderDocument(_ graph: RenderGraph, _ edit: EditModel) throws -> RenderResult {
        let options = RenderOptions(
            canvas: documentCanvas(edit), canvasRole: .document, scale: 1,
            display: DisplayOptions(primaries: .sRGB, bitDepth: 16, headroom: 1),
            useCache: false, wantsPixels: false, collectHistogram: true,
            histogramBins: 256, histogramSampleLongEdge: Histogram.frameSampleLongEdge)
        return try graph.render(edit, options: options)
    }

    /// The same options `measureHistogram` builds, but with an explicit sample grid (the reference
    /// path 372 already covers the quad for). Used by the F81 comparison.
    private func renderGridReference(_ graph: RenderGraph, _ edit: EditModel) throws -> RenderResult {
        let crop = edit.geometry.outputPixels(in: source)
        let options = RenderOptions(
            scale: Histogram.sampleScale(for: crop),
            display: DisplayOptions(primaries: .sRGB, bitDepth: 16, headroom: 1),
            useCache: false, wantsPixels: false, collectHistogram: true,
            histogramBins: 256, histogramSampleLongEdge: Histogram.maxLongEdge)
        return try graph.render(edit, options: options)
    }

    /// Independent CPU expectation for the red series of a scene-linear grid, with the sentinel
    /// removed: bins/tail are the photograph's samples, `excluded` counts the sentinel texels.
    private func expectedRed(_ sample: LinearSample) -> (bins: [Int], hdrBins: [Int],
                                                         belowZero: Int, excluded: Int) {
        let sentinel = Float16(-65504)
        var bins = [Int](repeating: 0, count: 256)
        var hdr = [Int](repeating: 0, count: Histogram.hdrBinCount)
        var below = 0, excluded = 0
        for i in stride(from: 0, to: sample.rgba.count, by: 4) {
            let h = sample.rgba[i]
            if h == sentinel { excluded += 1; continue }
            let v = Float(h)
            if v < 0 { below += 1; continue }
            if v > 1 {
                let stop = log2(v) * Float(Histogram.hdrBinsPerStop)
                let index: Int
                if !(stop < Float(Histogram.hdrBinCount)) {
                    index = Histogram.hdrBinCount - 1
                } else if !(stop > 0) {
                    index = 0
                } else {
                    index = Int(stop)
                }
                hdr[index] += 1
            } else {
                let code = Histogram.srgbEncode(v) * 256
                let index = code >= 256 ? 255 : (code > 0 ? Int(code) : 0)
                bins[index] += 1
            }
        }
        return (bins, hdr, below, excluded)
    }

    /// The covered grid-cell count, recomputed on the CPU from the render's own quad — the same
    /// independent arithmetic `HistogramMatte372Tests` uses.
    private func coveredSampleCount(_ result: RenderResult, canvas: ImageSize) throws
        -> (total: Int, inside: Int, outside: Int) {
        let grid = try XCTUnwrap(result.histogramSample, "no scene-linear sample grid")
        let quad = try XCTUnwrap(result.photoQuad, "no photograph quad")
        let picture = result.drawnRect
        let w = Float(max(canvas.width, 1)), h = Float(max(canvas.height, 1))
        var cx: Float = 0, cy: Float = 0
        let points = quad.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
        for p in points { cx += p.x / w; cy += p.y / h }
        let centre = SIMD2<Float>(cx / 4, cy / 4)
        let planes: [SIMD4<Float>] = (0..<4).map { i in
            let a = SIMD2<Float>(points[i].x / w, points[i].y / h)
            let b = SIMD2<Float>(points[(i + 1) % 4].x / w, points[(i + 1) % 4].y / h)
            let ex = b.x - a.x, ey = b.y - a.y
            let len = (ex * ex + ey * ey).squareRoot()
            var n = SIMD2<Float>(ey / len, -ex / len)
            if n.x * (centre.x - a.x) + n.y * (centre.y - a.y) > 0 { n = -n }
            return SIMD4<Float>(n.x, n.y, n.x * a.x + n.y * a.y + 1e-6, 0)
        }
        func inside(_ p: SIMD2<Float>) -> Bool {
            planes.allSatisfy { p.x * $0.x + p.y * $0.y <= $0.z }
        }
        let stepX = Float(Double(picture.width) / Double(grid.width))
        let stepY = Float(Double(picture.height) / Double(grid.height))
        var insideCount = 0
        for y in 0..<grid.height {
            for x in 0..<grid.width {
                let fx = (Float(x) + 0.5) * stepX
                let fy = (Float(y) + 0.5) * stepY
                var tx = UInt32(floor(fx)), ty = UInt32(floor(fy))
                tx = min(tx, UInt32(picture.width - 1)) + UInt32(picture.x)
                ty = min(ty, UInt32(picture.height - 1)) + UInt32(picture.y)
                if inside(SIMD2<Float>((Float(tx) + 0.5) / w, (Float(ty) + 0.5) / h)) {
                    insideCount += 1
                }
            }
        }
        return (grid.width * grid.height, insideCount, grid.width * grid.height - insideCount)
    }

    // MARK: - F80: linear coverage removal keeps bin 0 and belowZero

    /// The pure removal rule, on a synthetic grid whose outside columns are the exact `−65504`
    /// sentinel and whose inside has both real black (`v = 0`, bin 0) and real negative red
    /// (`v = −0.02`, belowZero). The removal must equal measuring the inside alone.
    func testF80LinearRemovalKeepsBinZeroAndBelowZero() throws {
        let w = 10, h = 10
        let sentinel = Float16(-65504)
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                if x < 2 || x >= 8 {
                    rgba[o] = sentinel; rgba[o + 1] = sentinel
                    rgba[o + 2] = sentinel; rgba[o + 3] = sentinel
                } else if x < 5 {
                    rgba[o] = 0; rgba[o + 1] = 0; rgba[o + 2] = 0; rgba[o + 3] = 1
                } else {
                    rgba[o] = Float16(-0.02); rgba[o + 1] = Float16(0.2)
                    rgba[o + 2] = Float16(0.3); rgba[o + 3] = 1
                }
            }
        }
        let sample = LinearSample(width: w, height: h, rgba: rgba)
        let raw = Histogram.compute(sample)
        let quad = [CGPoint(x: 2, y: 0), CGPoint(x: 8, y: 0),
                    CGPoint(x: 8, y: 10), CGPoint(x: 2, y: 10)]
        let coverage = try XCTUnwrap(HistogramCoverage(quad: quad,
                                                       canvas: ImageSize(width: w, height: h)),
                                     "a strip inside the canvas must need coverage")
        let rect = ImageRect(x: 0, y: 0, width: w, height: h)
        let fixed = coverage.removingExcludedSamples(from: raw, rgba: rgba, width: w,
                                                     rect: rect, encoded: false)

        // The inside alone, for the exact comparator.
        var inner = [Float16]()
        inner.reserveCapacity(6 * h * 4)
        for y in 0..<h {
            for x in 2..<8 {
                let o = (y * w + x) * 4
                inner.append(contentsOf: rgba[o..<(o + 4)])
            }
        }
        let clean = Histogram.compute(LinearSample(width: 6, height: h, rgba: inner))

        print("812 F80 synthetic: excluded \(w * h - 60), raw R bin0 \(raw.red.bins[0]) "
              + "belowZero \(raw.red.belowZero) total \(raw.red.total) → fixed bin0 "
              + "\(fixed.red.bins[0]) belowZero \(fixed.red.belowZero) total \(fixed.red.total) "
              + "sampleCount \(fixed.sampleCount)")

        XCTAssertEqual(fixed.red.bins[0], 30, "the 30 real black samples stay in bin 0")
        XCTAssertEqual(fixed.red.bins, clean.red.bins)
        XCTAssertEqual(fixed.red.hdrBins, clean.red.hdrBins)
        XCTAssertEqual(fixed.red.belowZero, 30, "the 30 real negatives stay in belowZero")
        XCTAssertEqual(fixed.red.belowZero, clean.red.belowZero)
        XCTAssertEqual(fixed.sampleCount, 60)
        for channel in Histogram.Channel.allCases {
            XCTAssertEqual(fixed[channel].total, fixed.sampleCount,
                           "\(channel.rawValue): total must equal sampleCount after removal")
        }
        XCTAssertEqual(fixed.green.bins, clean.green.bins)
        XCTAssertEqual(fixed.blue.bins, clean.blue.bins)
        XCTAssertEqual(fixed.luma.bins, clean.luma.bins)
    }

    /// The same rule through a real rotated document render: real black block in the photograph,
    /// `000000` matte corners outside the quad.
    func testF80RotatedRenderKeepsRealBinZeroAndTotal() throws {
        let graph = try makeGraph(greyWithBlackBlock())
        let edit = document(15)
        let result = try renderDocument(graph, edit)
        defer { if let t = result.output { graph.recycle(output: t) } }
        let histogram = try XCTUnwrap(result.histogram)
        let sample = try XCTUnwrap(result.histogramSample)
        let expected = expectedRed(sample)

        print("812 F80 render 15°: grid \(sample.width)×\(sample.height), excluded "
              + "\(expected.excluded), R bin0 \(histogram.red.bins[0]) (expected "
              + "\(expected.bins[0])), belowZero \(histogram.red.belowZero), total "
              + "\(histogram.red.total) sampleCount \(histogram.sampleCount)")

        XCTAssertGreaterThan(expected.bins[0], 0, "the fixture's black block must be real bin 0")
        XCTAssertGreaterThan(expected.excluded, 0, "θ = 15° must exclude the corners")
        XCTAssertEqual(histogram.red.bins[0], expected.bins[0],
                       "the matte sentinel must not be subtracted from the real black bin")
        XCTAssertEqual(histogram.red.bins, expected.bins)
        XCTAssertEqual(histogram.red.belowZero, expected.belowZero)
        for channel in Histogram.Channel.allCases {
            XCTAssertEqual(histogram[channel].total, histogram.sampleCount,
                           "\(channel.rawValue): total == sampleCount")
        }
        XCTAssertEqual(histogram.sampleCount,
                       sample.width * sample.height - expected.excluded)
    }

    // MARK: - F81: measureHistogram excludes the quad's corners

    func testF81MeasureHistogramExcludesRotatedAndKeystonedCorners() throws {
        for (label, edit) in [("15°", document(15)), ("v+60", document(0, 60))] {
            let graph = try makeGraph(uniformGrey(), identity: "histogram-812-f81-\(label)")
            let measured = try graph.measureHistogram(edit, bins: 256, headroom: 1)

            let reference = try renderGridReference(graph, edit)
            defer { if let t = reference.output { graph.recycle(output: t) } }
            let refHistogram = try XCTUnwrap(reference.histogram)
            let counted = try coveredSampleCount(reference, canvas: reference.canvas)

            print("812 F81 \(label): measureHistogram sampleCount \(measured.sampleCount) "
                  + "bin0 \(measured.red.bins[0]); grid reference sampleCount "
                  + "\(refHistogram.sampleCount) bin0 \(refHistogram.red.bins[0]); "
                  + "CPU covered \(counted.inside) of \(counted.total) (outside \(counted.outside))")

            XCTAssertEqual(measured.sampleCount, counted.inside,
                           "\(label): sampleCount must be the covered pixel count")
            XCTAssertEqual(measured.sampleCount, refHistogram.sampleCount,
                           "\(label): measureHistogram must agree with the sample-grid path")
            XCTAssertEqual(measured.red.bins[0], refHistogram.red.bins[0],
                           "\(label): the same covered pixels as the sample-grid path")
            XCTAssertLessThan(measured.red.bins[0] * 1000, counted.outside,
                              "\(label): bin 0 must not hold the corner matte "
                              + "(\(measured.red.bins[0]) vs \(counted.outside) excluded texels)")
            XCTAssertEqual(measured.red.bins, refHistogram.red.bins,
                           "\(label): same covered pixels on both paths")
            XCTAssertGreaterThan(counted.outside, 0,
                                 "\(label): the fixture must actually leave corners outside")
        }
    }

    /// The whole-canvas `collectHistogram` fallback (no sample grid) must exclude the quad's
    /// corners too, not just the sample-grid path.
    func testF81WholeCanvasFallbackExcludesCorners() throws {
        let graph = try makeGraph(uniformGrey(), identity: "histogram-812-f81-fallback")
        let edit = document(15)
        let options = RenderOptions(
            canvas: documentCanvas(edit), canvasRole: .document, scale: 1,
            display: DisplayOptions(primaries: .sRGB, bitDepth: 16, headroom: 1),
            useCache: false, wantsPixels: false, collectHistogram: true, histogramBins: 256)
        let result = try graph.render(edit, options: options)
        defer { if let t = result.output { graph.recycle(output: t) } }
        let histogram = try XCTUnwrap(result.histogram)
        let excluded = result.canvas.width * result.canvas.height - histogram.sampleCount
        print("812 F81 fallback: canvas \(result.canvas.keyString), sampleCount "
              + "\(histogram.sampleCount), excluded \(excluded), bin0 \(histogram.red.bins[0])")
        XCTAssertGreaterThan(excluded, 0)
        XCTAssertLessThan(histogram.red.bins[0] * 1000, excluded,
                          "the fallback must not file the corner matte in bin 0")
        for channel in Histogram.Channel.allCases {
            XCTAssertEqual(histogram[channel].total, histogram.sampleCount)
        }
    }

    // MARK: - F82: same-headroom clippedFraction is the stored clippedScreen

    func testF82SameHeadroomReturnsStoredClippedScreenSynthetic() {
        // 8 pixels: 4 at linear 0.995 (code bin 255 but below screenCeilingFloor for headroom 1)
        // and 4 at 1.2 (above it). The stored clippedScreen is exactly 4/8.
        let w = 4, h = 2
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let r: Float = i < 4 ? 0.995 : 1.2
            rgba[i * 4] = Float16(r)
            rgba[i * 4 + 1] = Float16(0.5)
            rgba[i * 4 + 2] = Float16(0.5)
            rgba[i * 4 + 3] = 1
        }
        let histogram = Histogram.compute(LinearSample(width: w, height: h, rgba: rgba),
                                          bins: 256, headroom: 1)
        let channel = histogram.red
        let stored = channel.clippedScreen
        let derivedAtSame = channel.clippedFraction(atOrAbove: histogram.headroom)
        print("812 F82 synthetic: stored clippedScreen \(stored), clippedFraction(headroom "
              + "\(histogram.headroom)) \(derivedAtSame)")

        XCTAssertEqual(channel.bins[255], 4, "0.995 lands in the last SDR bin")
        XCTAssertEqual(stored, 0.5, accuracy: 1e-12)
        XCTAssertEqual(derivedAtSame, stored, accuracy: 0,
                       "same headroom must return the stored clippedScreen bit for bit")
        // A different headroom still derives monotonically (and here is 0 because 1.2 < ceiling).
        let at2 = channel.clippedFraction(atOrAbove: 2)
        XCTAssertLessThanOrEqual(at2, derivedAtSame)
    }

    func testF82SameHeadroomReturnsStoredClippedScreenRealMeasurement() throws {
        let graph = try makeGraph(halfBelowCeiling(), identity: "histogram-812-f82")
        let measured = try graph.measureHistogram(.neutral, bins: 256, headroom: 1)
        let channel = measured.red
        let stored = channel.clippedScreen
        let derived = channel.clippedFraction(atOrAbove: measured.headroom)
        print("812 F82 real: stored clippedScreen \(stored), clippedFraction(headroom "
              + "\(measured.headroom)) \(derived), bin255 \(channel.bins[255])")

        XCTAssertGreaterThan(stored, 0.1, "the right half must be above the ceiling")
        XCTAssertLessThan(stored, 0.9, "the left half must be below the ceiling")
        XCTAssertEqual(derived, stored, accuracy: 0)
        let atHigher = channel.clippedFraction(atOrAbove: 2)
        XCTAssertLessThanOrEqual(atHigher, derived)
    }

    // MARK: - F83: the sentinel is not a readable texel

    func testF83SentinelTexelIsNilAndRealNegativeIsKept() {
        let w = 3, h = 1
        let sentinel = Float16(-65504)
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        // x = 0: the sample lattice's excluded sentinel (all four channels).
        rgba[0] = sentinel; rgba[1] = sentinel; rgba[2] = sentinel; rgba[3] = sentinel
        // x = 1: real negative light — must stay readable.
        rgba[4] = Float16(-0.02); rgba[5] = Float16(0.2); rgba[6] = Float16(0.3); rgba[7] = 1
        // x = 2: ordinary grey.
        rgba[8] = Float16(0.18); rgba[9] = Float16(0.18); rgba[10] = Float16(0.18); rgba[11] = 1
        let sample = LinearSample(width: w, height: h, rgba: rgba)

        XCTAssertNil(sample.texel(x: 0, y: 0), "the excluded sentinel must not be a reading")
        let negative = sample.texel(x: 1, y: 0)
        XCTAssertNotNil(negative, "real negative light must stay readable")
        XCTAssertEqual(negative?.red ?? 0, -0.02, accuracy: 1e-4)
        XCTAssertEqual(negative?.green ?? 0, 0.2, accuracy: 1e-4)
        let grey = sample.texel(x: 2, y: 0)
        XCTAssertEqual(grey?.red ?? 0, 0.18, accuracy: 1e-4)
    }

    func testF83RotatedRenderGridSentinelsAndNegativePixels() throws {
        let graph = try makeGraph(greyWithBlackBlock())
        let result = try renderDocument(graph, document(15))
        defer { if let t = result.output { graph.recycle(output: t) } }
        let grid = try XCTUnwrap(result.histogramSample)
        let sentinel = Float16(-65504)
        var checkedSentinel = false
        for y in 0..<grid.height {
            for x in 0..<grid.width {
                let o = (y * grid.width + x) * 4
                if grid.rgba[o] == sentinel {
                    XCTAssertNil(grid.texel(x: x, y: y),
                                 "excluded grid texel (\(x),\(y)) must have no reading")
                    checkedSentinel = true
                } else if let texel = grid.texel(x: x, y: y) {
                    XCTAssertGreaterThanOrEqual(texel.red, 0)
                }
            }
        }
        XCTAssertTrue(checkedSentinel, "the rotated fixture must have excluded grid texels")
    }
}
