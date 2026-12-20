import XCTest
import Metal
@testable import PhotonsCore

final class FilmRenderTests: XCTestCase {
    typealias RGB = SIMD3<Float>

    func graph(_ w: Int = 96, _ h: Int = 48, pixel: (Int, Int) -> RGB) throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        var rgba = [Float16]()
        rgba.reserveCapacity(4 * w * h)
        for y in 0..<h {
            for x in 0..<w {
                let rgb = pixel(x, y)
                rgba += [Float16(rgb.x), Float16(rgb.y), Float16(rgb.z), 1]
            }
        }
        let image = LinearImage(width: w, height: h, rgba: rgba,
                                colorSpace: "extendedLinearSRGB", decoderVersion: "film-test")
        return try RenderGraph(input: RenderInput(image: image, identity: "film-test"))
    }

    func pixels(_ graph: RenderGraph, _ edit: EditModel, linear: Bool = false,
                window: ImageRect? = nil, cache: Bool = true) throws -> [Float16] {
        let options = RenderOptions(outputWindow: window, display: .init(linearOutput: linear), useCache: cache)
        return try XCTUnwrap(graph.render(edit, options: options).display).rgba
    }

    func testAllStocksMatchFilmLabAndBypassIsExact() throws {
        // FilmLab 1.0 render_linear([.50, .22, .12]) reference values.
        let reference: [RGB] = [RGB(184,135,107), RGB(186,137,107), RGB(184,136,107), RGB(186,137,104),
            RGB(181,138,106), RGB(180,136,109), RGB(182,139,107), RGB(181,136,109),
            RGB(184,138,105), RGB(191,144,108), RGB(191,145,114), RGB(191,139,97),
            RGB(184,136,102), RGB(183,137,107)]
        let g = try graph { _,_ in RGB(0.50, 0.22, 0.12) }
        var edit = EditModel.neutral
        let initial = try pixels(g, edit)
        XCTAssertEqual(FilmStock.allCases.count, reference.count)
        for (stock, expected) in zip(FilmStock.allCases, reference) {
            edit.film.stock = stock
            let out = try pixels(g, edit)
            for c in 0..<3 {
                XCTAssertEqual(Float(out[c]) * 255, expected[c], accuracy: 1.1, stock.rawValue)
            }
        }
        edit.film.stock = nil
        XCTAssertEqual(try pixels(g, edit), initial)
        XCTAssertFalse(edit.renderStages.contains(.film))
    }

    func testReversalStocksMatchFilmLabTransmissionWithAndWithoutMTF() throws {
        // FilmLab 1.0 Emulsion.output with no negative separation matrix.
        // Sample the centre of wide patches so MTF sees a constant field.
        let patches = [RGB(repeating: 0.18), RGB(repeating: 0.72), RGB(0.11, 0.21, 0.55)]
        let reference: [(FilmStock, RGB, RGB)] = [
            (.e100, RGB(218,219,222), RGB(83,129,181)),
            (.rdpIII, RGB(223,223,223), RGB(86,125,167)),
            (.rvp50, RGB(219,228,229), RGB(83,131,184)),
        ]
        let width = patches.count * 128
        let g = try graph(width, 16) { x, _ in patches[x / 128] }
        for (stock, bright, blue) in reference {
            for mtf in [false, true] {
                var edit = EditModel(film: .init(stock: stock, mtf: mtf))
                edit.sharpen.amount = 0
                let result = try pixels(g, edit)
                for (index, expected) in [RGB(repeating: 118), bright, blue].enumerated() {
                    let offset = 4 * (8 * width + index * 128 + 64)
                    for c in 0..<3 {
                        XCTAssertEqual(Float(result[offset + c]) * 255, expected[c], accuracy: 1.1,
                                       "\(stock.rawValue) patch \(index) channel \(c), MTF \(mtf)")
                    }
                }
            }
        }
    }

    func testFilmExposureSamplesFilmLabThenCompensatesInLinearLight() throws {
        // FilmLab render_linear([.50, .22, .12], "Portra400", ev=stops).
        // Undo the 8-bit transfer and apply one correction for the patch's
        // luminance. The correction must keep the three channel ratios.
        let samples: [(Double, RGB)] = [
            (-3, RGB(67,32,17)), (-1, RGB(145,95,69)), (-0.5, RGB(166,115,87)),
            (0, RGB(186,137,107)), (0.5, RGB(203,159,129)),
            (1, RGB(218,179,152)), (3, RGB(254,233,221))
        ]
        let g = try graph { _, _ in RGB(0.5, 0.22, 0.12) }
        let y: Float = 0.5 * 0.2126 + 0.22 * 0.7152 + 0.12 * 0.0722
        var edit = EditModel(film: .init(stock: .portra400))
        for (ev, reference) in samples {
            edit.film.exposure = ev
            let result = try pixels(g, edit, linear: true)
            let correction = (Float(exp2(-ev)) + y) / (1 + y)
            for c in 0..<3 {
                let code = reference[c] / 255
                let expected = pow((code + 0.055) / 1.055, 2.4) * correction
                // Half a Python 8-bit code can span 0.006 in linear RGB at −3 EV.
                XCTAssertEqual(Float(result[c]), expected, accuracy: 0.008, "EV \(ev), channel \(c)")
            }
            XCTAssertEqual(result[3], 1)
            XCTAssertEqual(result, try pixels(g, edit, linear: true, cache: false))
        }
    }

    func testFilmExposureRetainsHighlightSeparationAndChangesTheToe() throws {
        let grey: [Float] = [0.02, 0.18, 0.72, 1.0]
        let g = try graph { x, _ in RGB(repeating: grey[x / 24]) }
        var edit = EditModel(film: .init(stock: .portra400))
        edit.sharpen.amount = 0
        let base = try pixels(g, edit, linear: true)
        edit.film.exposure = 1
        let shifted = try pixels(g, edit, linear: true)
        func y(_ data: [Float16], _ patch: Int) -> Float {
            let i = 4 * (24 * patch + 12)
            return Float(data[i]) * 0.2126 + Float(data[i+1]) * 0.7152 + Float(data[i+2]) * 0.0722
        }
        XCTAssertGreaterThan(y(shifted, 0), y(base, 0) * 1.4)
        XCTAssertGreaterThan(y(shifted, 2), y(base, 2) * 0.85)
        XCTAssertLessThan(y(shifted, 2), y(base, 2) * 0.98)

        // At +3 EV a uniform 1/8 gain used to collapse 0.72 and 1.0
        // to 0.119 and 0.121, leaving only 2.45 stops from 0.02 to 0.72.
        edit.film.exposure = 3
        let pushed = try pixels(g, edit, linear: true)
        XCTAssertEqual(y(pushed, 1), y(base, 1), accuracy: 0.015)
        XCTAssertGreaterThan(y(pushed, 3) - y(pushed, 2), 0.06)
        XCTAssertGreaterThan(log2(y(pushed, 2) / y(pushed, 0)), 4)
    }

    func testLightExposureMatchesPreExposedFilmInputWithAndWithoutMTF() throws {
        let input = RGB(0.42, 0.22, 0.12)
        let g = try graph(1024, 16) { _, _ in input }
        let preExposed = try graph(1024, 16) { _, _ in input * 2 }
        for ev in [-3.0, -1.0, 0, 1.0, 3.0] {
            var edit = EditModel(film: .init(stock: .portra400, exposure: ev))
            edit.sharpen.amount = 0
            let reference = try pixels(preExposed, edit, linear: true)
            edit.light.exposure = 1
            let plain = try pixels(g, edit, linear: true)
            edit.film.mtf = true
            let filtered = try pixels(g, edit, linear: true)
            // On a constant field MTF has unity DC gain at every scale.
            for c in 0..<3 {
                XCTAssertEqual(Float(plain[c]), Float(reference[c]), accuracy: 0.003, "EV \(ev)")
                XCTAssertEqual(Float(filtered[c]), Float(plain[c]), accuracy: 0.003, "EV \(ev)")
            }
            XCTAssertEqual(edit.light.exposure, 1)
        }
    }

    func testDefaultSharpenDoesNotClipFilmInputAndMatteStaysBlack() throws {
        let g = try graph { x,_ in RGB(repeating: x < 48 ? 4.925 : 8.0) }
        var edit = EditModel.neutral
        _ = try pixels(g, edit)
        edit.film.stock = .portra400
        let options = RenderOptions(display: .init(linearOutput: true, highlightCeiling: 16))
        let data = try XCTUnwrap(g.render(edit, options: options).display).rgba
        XCTAssertGreaterThan(Float(data[4*72]), Float(data[4*24]) + 0.004)
        let boxed = try XCTUnwrap(g.render(edit, options: .init(canvas: ImageSize(width: 96, height: 96))).display)
        XCTAssertEqual(Array(boxed.rgba.prefix(3)), [0,0,0])
    }

    func testAllStocksPreserveSceneHeadroomAcrossTheFilmExposureRange() throws {
        let g = try graph { x, _ in RGB(repeating: Float(1 << (x / 24))) }
        for stock in FilmStock.allCases {
            var edit = EditModel(film: .init(stock: stock))
            edit.sharpen.amount = 0
            for ev in [-3.0, 0, 3.0] {
                edit.film.exposure = ev
                let options = RenderOptions(display: .init(linearOutput: true, highlightCeiling: 16))
                let data = try XCTUnwrap(g.render(edit, options: options).display).rgba
                let label = "\(stock.rawValue) at \(ev) EV"
                for c in 0..<3 {
                    let white = Float(data[4 * 12 + c])
                    for step in 1...3 {
                        let v = Float(data[4 * (24 * step + 12) + c])
                        XCTAssertEqual(v, white * Float(1 << step), accuracy: 0.01, label)
                    }
                    XCTAssertGreaterThan(Float(data[4 * 60 + c]), 1, label)
                }
            }
        }
    }

    func testLightMovesTheHistogramPastWhiteWhileSDRAndThePictureCeilingStillApply() throws {
        let g = try graph(1024, 16) { x, _ in RGB(repeating: x < 512 ? 0.18 : 0.72) }
        let preExposed = try graph(1024, 16) { x, _ in RGB(repeating: x < 512 ? 0.72 : 2.88) }
        var edit = EditModel(film: .init(stock: .rdpIII, exposure: 1, mtf: true, grain: true))
        XCTAssertEqual(try g.measureHistogram(edit).luma.hdrTotal, 0)
        let base = try pixels(g, edit, linear: true)
        let reference = try pixels(preExposed, edit, linear: true)
        edit.light.exposure = 2
        let bright = try pixels(g, edit, linear: true)
        for x in [256, 768] {
            XCTAssertGreaterThan(bright[4*x], base[4*x])
            XCTAssertEqual(Float(bright[4*x]), Float(reference[4*x]), accuracy: 0.005)
        }
        XCTAssertGreaterThan(bright[4*768], 1)
        let hist = try g.measureHistogram(edit, headroom: 1)
        XCTAssertGreaterThan(hist.luma.hdrTotal, hist.sampleCount / 3)
        XCTAssertEqual(hist.luma.hdrBins, try g.measureHistogram(edit, headroom: 4).luma.hdrBins)
        XCTAssertEqual(try g.measureHistogram(edit, ceiling: 1).luma.hdrTotal, 0)
        XCTAssertEqual(try g.measureHistogram(edit, sdrProof: true).luma.hdrTotal, 0)
        let sdr = try pixels(g, edit)
        XCTAssertLessThanOrEqual(sdr[4*768], 1)
        XCTAssertEqual(Float(sdr[4*768]), 1, accuracy: 0.001)
        let hdr = try XCTUnwrap(g.render(edit, options: .init(display: .init(headroom: 4))).display)
        XCTAssertGreaterThan(hdr.rgba[4*768], 1)
    }

    func testColouredHighlightsKeepRatiosThroughMTFAndGrain() throws {
        let g = try graph(1024, 16) { _, _ in RGB(4, 1.6, 0.7) }
        for mtf in [false, true] {
            var edit = EditModel(film: .init(stock: .portra400, exposure: 1, mtf: mtf, grain: true))
            edit.sharpen.amount = 0
            let full = try pixels(g, edit, linear: true)
            XCTAssertGreaterThan(full[0], 1)
            XCTAssertGreaterThan(full[0], full[1])
            XCTAssertGreaterThan(full[1], full[2])
            edit.light.exposure = -2
            let dark = try pixels(g, edit, linear: true)
            for i in 0..<3 {
                XCTAssertEqual(Float(full[i]), 4 * Float(dark[i]), accuracy: 0.005)
            }
        }
    }
}

extension FilmRenderTests {
    func testMTFRespectsFlatFieldsAndChangesWithExposureAndFrameScale() throws {
        // Odd sizes also exercise the last partial threadgroup and downsample cell.
        for width in [961, 2401] {
            let g = try graph(width, 33) { x, _ in
                RGB(repeating: x < width/2 ? 0.18 : (x.isMultiple(of: 2) ? 0.08 : 0.45))
            }
            var edit = EditModel(film: .init(stock: .portra400))
            edit.sharpen.amount = 0
            let base = try pixels(g, edit)
            edit.film.mtf = true
            let filtered = try pixels(g, edit)
            XCTAssertTrue(filtered.allSatisfy { $0.isFinite })
            for c in 0..<3 {
                XCTAssertEqual(Float(filtered[c]), Float(base[c]), accuracy: 0.001)
            }
            let i = 4 * (width - 50)
            XCTAssertGreaterThan(abs(Float(filtered[i]) - Float(base[i])), 0.001)
            // Measure the effect of the filter separately from the color response.
            edit.film.exposure = -2
            let under = try pixels(g, edit)
            edit.film.mtf = false
            let plain = try pixels(g, edit)
            let first = Float(filtered[i]) - Float(base[i])
            let second = Float(under[i]) - Float(plain[i])
            XCTAssertGreaterThan(abs(first - second), 0.001)
        }
    }

    func testTinyPreviewBypassesUnstableMTFFit() throws {
        let g = try graph(224, 40) { x,_ in RGB(repeating: Float(x%10) / 10) }
        var edit = EditModel(film: .init(stock: .rdpIII))
        let unfiltered = try pixels(g, edit)
        edit.film.mtf = true
        XCTAssertEqual(try pixels(g, edit), unfiltered)
    }

    func testEqualPixelDensityGivesTheSameMTFAndGrainAcrossFilmFormats() throws {
        // Different panoramas, all sampled at 60 pixels per millimetre.
        let widths: [(FilmFormat, Int)] = [(.aps, 1416), (.film135, 2160), (.sixByNine, 5040),
                                            (.fourByFive, 7620), (.eightByTen, 15240)]
        var reference: [Float16]?
        for (format, width) in widths {
            let g = try graph(width, 16) { x, _ in RGB(repeating: x.isMultiple(of: 2) ? 0.1 : 0.4) }
            var edit = EditModel(film: .init(stock: .portra400, mtf: true, grain: true, format: format))
            edit.sharpen.amount = 0
            let full = try pixels(g, edit)
            let patch = Array(full[512*4 ..< 576*4])
            if let reference {
                XCTAssertEqual(patch, reference, format.rawValue)
            } else {
                reference = patch
            }
        }
    }

    func testFormatControlsEachSpatialEffectWithoutChangingFilmColour() throws {
        let g = try graph(6000, 24) { x, _ in RGB(repeating: x.isMultiple(of: 2) ? 0.1 : 0.4) }
        var edit = EditModel(film: .init(stock: .portra400))
        edit.sharpen.amount = 0
        for (mtf, grain) in [(false, false), (true, false), (false, true), (true, true)] {
            edit.film.mtf = mtf
            edit.film.grain = grain
            edit.film.format = .film135
            let small = try pixels(g, edit)
            edit.film.format = .fourByFive
            let large = try pixels(g, edit)
            XCTAssertEqual(small != large, mtf || grain)
            let window = try pixels(g, edit, window: .init(x: 1200, y: 0, width: 400, height: 24), cache: false)
            for i in 0..<48 {
                XCTAssertEqual(Float(large[1400*4+i]), Float(window[200*4+i]), accuracy: 0.002)
            }
        }
    }

    func testMTFWindowUsesWholeFrameScaleAndLeavesMatteAlone() throws {
        let g = try graph(3000, 48) { x, _ in RGB(repeating: x.isMultiple(of: 2) ? 0.1 : 0.4) }
        var edit = EditModel(film: .init(stock: .vision5207, mtf: true))
        edit.sharpen.amount = 0
        let full = try pixels(g, edit)
        // Python apply_mtf on alternating .1 / .4 scene grey at 3000 px.
        let expected: [Float] = [114,105,101,145,155,159]
        for i in expected.indices {
            XCTAssertEqual(Float(full[1400*4 + (i/3)*4 + i%3])*255, expected[i], accuracy: 1.5)
        }
        let crop = try pixels(g, edit, window: .init(x: 1200, y: 0, width: 400, height: 48))
        for i in 0..<24 {
            XCTAssertEqual(Float(full[1400*4+i]), Float(crop[200*4+i]), accuracy: 0.002)
        }
        let boxed = try XCTUnwrap(g.render(edit, options: .init(canvas: .init(width: 640, height: 160))).display)
        XCTAssertEqual(Array(boxed.rgba.prefix(3)), [0,0,0])
    }
}

extension FilmRenderTests {
    func testGrainIsStableWhenPanningAndWithMTF() throws {
        let g = try graph(2400, 48) { _,_ in RGB(repeating: 0.18) }
        var edit = EditModel(film: .init(stock: .vision5219))
        edit.sharpen.amount = 0
        for mtf in [false, true] {
            edit.film.mtf = mtf
            edit.film.grain = false
            let plain = try pixels(g, edit)
            edit.film.grain = true
            let full = try pixels(g, edit)
            XCTAssertNotEqual(full, plain)
            XCTAssertEqual(full, try pixels(g, edit, cache: false))
            let window = try pixels(g, edit, window: .init(x: 365, y: 0, width: 512, height: 48))
            for y in 0..<48 {
                let i = (2400*y+365)*4
                let j = 512*y*4
                XCTAssertEqual(full[i..<(i+2048)], window[j..<(j+2048)])
            }
        }
    }

    func testGrainEnergyTracksStockSpeedAndFilmExposure() throws {
        let g = try graph(6000, 12) { _,_ in RGB(repeating: 0.18) }
        func energy(_ stock: FilmStock, _ shift: Double) throws -> Double {
            var e = EditModel(film: .init(stock: stock, exposure: shift))
            e.sharpen.amount = 0
            let plain = try pixels(g, e)
            e.film.grain = true
            let grained = try pixels(g, e)
            var sum = 0.0, squares = 0.0
            for i in stride(from: 1, to: plain.count, by: 4) {
                let d = Double(grained[i]) - Double(plain[i])
                sum += d
                squares += d * d
            }
            let count = Double(plain.count / 4)
            XCTAssertEqual(sum / count, 0, accuracy: 0.001)
            return squares / count
        }
        let normal = try energy(.portra400, 0)
        XCTAssertGreaterThan(try energy(.portra800, 0), normal)
        XCTAssertGreaterThan(normal, try energy(.vision5203, 0))
        XCTAssertGreaterThan(try energy(.portra400, -2), normal)
        XCTAssertLessThan(try energy(.portra400, 2), normal)
    }
}

extension FilmRenderTests {
    func testFilmMeterKeepsSeparatePeaksThroughDefaultSharpenAtHighLightGain() throws {
        // At Light +8 and film -3 the first two patches land at +6 and +7.
        // The third falls beyond the axis and must still count in its last bin.
        let stops = [1, 2, 4]
        let g = try graph(192, 32) { x, _ in RGB(repeating: 0.18 * exp2(Float(stops[x / 64]))) }
        var edit = EditModel(film: .init(stock: .rdpIII, exposure: -3))
        XCTAssertTrue(edit.hasSharpen)
        for light in [0.0, 4, 8] {
            edit.light.exposure = light
            let meter = try XCTUnwrap(g.measureHistogram(edit).filmInput)
            let bins = meter.bins(exposure: edit.film.exposure)
            XCTAssertEqual(bins.reduce(0, +), 192 * 32)
            for ev in stops {
                let i = bins.count / 2 + (ev + Int(light) - 3) * FilmExposureHistogram.binsPerStop
                XCTAssertGreaterThan(bins[min(i, bins.count - 1)], meter.sampleCount / 4,
                                     "Input +\(ev) EV, Light +\(light)")
            }
        }
    }

    func testLightAdjustmentsMoveBothFilmInputAndOutputAcrossCacheHits() throws {
        let values: [Float] = [0.01, 0.08, 0.36, 0.72]
        let g = try graph { x, _ in RGB(repeating: values[x / 24]) }
        var base = EditModel(film: .init(stock: .portra400))
        base.sharpen.amount = 0
        let options = RenderOptions(display: .init(linearOutput: true), collectHistogram: true)
        let initial = try g.render(base, options: options)
        let fields: [WritableKeyPath<LightGroup, Double>] = [\.shadows, \.midtones, \.highlights,
                                                             \.contrast, \.whites, \.blacks]
        for key in fields {
            var edit = base
            edit.light[keyPath: key] = 60
            let result = try g.render(edit, options: options)
            XCTAssertNotEqual(result.histogram?.filmInput, initial.histogram?.filmInput, "\(key)")
            XCTAssertNotEqual(result.display?.rgba, initial.display?.rgba, "\(key)")
            XCTAssertEqual(result.display?.rgba, try pixels(g, edit, linear: true, cache: false), "\(key)")
        }
    }

    func testExtremeContrastKeepsFilmInputFiniteUntilPictureCeiling() throws {
        let g = try graph { _, _ in RGB(repeating: 8) }
        var edit = EditModel(film: .init(stock: .portra400))
        edit.light.exposure = 8
        edit.light.contrast = 100
        let options = RenderOptions(display: .init(linearOutput: true, highlightCeiling: 2), collectHistogram: true)
        let frame = try g.render(edit, options: options)
        let meter = try XCTUnwrap(frame.histogram?.filmInput)
        XCTAssertEqual(meter.bins(exposure: 0).last, 96 * 48)
        let rgba = try XCTUnwrap(frame.display).rgba
        XCTAssertTrue(rgba.allSatisfy { $0.isFinite })
        XCTAssertEqual(Float(rgba[0]), 2, accuracy: 0.002)
    }

    func testFilmMeterUsesInputEVBeforeTheStockOrHDRSplitEvenOnCacheHits() throws {
        let stops = [-4, -3, 0, 3, 5, 6]
        let g = try graph(96, 32) { x, _ in RGB(repeating: 0.18 * exp2(Float(stops[x / 16]))) }
        var edit = EditModel.neutral
        edit.sharpen.amount = 0
        XCTAssertNil(try g.measureHistogram(edit).filmInput)
        edit.film = .init(stock: .rdpIII, exposure: 1)
        let plain = try pixels(g, edit)
        let options = RenderOptions(collectHistogram: true, histogramSampleLongEdge: 128)
        let hit = try g.render(edit, options: options)
        XCTAssertEqual(hit.display?.rgba, plain)
        XCTAssertTrue(hit.trace.skipped.contains(.film))
        let meter = try XCTUnwrap(hit.histogram?.filmInput)
        XCTAssertEqual(meter.sampleCount, 96 * 32)
        for f in [-3.0, 0, 0.5, 1, 3] {
            let bins = meter.bins(exposure: f)
            XCTAssertEqual(bins.reduce(0, +), meter.sampleCount)
            for ev in stops where Double(ev) + f < 8 {
                XCTAssertEqual(bins[128 + 16 * ev + Int(16 * f)], 16 * 32)
            }
        }
        edit.film.stock = .portra400
        let switched = try g.render(edit, options: options)
        XCTAssertTrue(switched.trace.skipped.contains(.toneMap))
        XCTAssertEqual(switched.histogram?.filmInput, meter)
        XCTAssertNotEqual(switched.display?.rgba, plain)
        edit.light.exposure = 2
        let proof = try g.measureHistogram(edit, ceiling: 1, sdrProof: true)
        XCTAssertEqual(proof.filmInput?.bins(exposure: 0), meter.bins(exposure: 2))
        XCTAssertEqual(proof.luma.hdrTotal, 0)
        edit.light.blackOffset = 0.01
        XCTAssertNotEqual(try g.measureHistogram(edit).filmInput, proof.filmInput)
        let boxed = try g.render(edit, options: .init(canvas: .init(width: 96, height: 96),
                                                       collectHistogram: true))
        XCTAssertEqual(boxed.histogram?.filmInput?.sampleCount, meter.sampleCount)
    }

    func testFilmMeterPreservesTrueBlackButSkipsInvalidAndTransparentSamples() throws {
        let sample = LinearSample(width: 6, height: 1, rgba: [
            0,0,0,1, 0,0,0,0, .nan,0,0,1, HistogramSnapshot.excludedSample,0,0,1,
            0.18,0.18,0.18,1, 92,92,92,1
        ])
        let meter = FilmExposureHistogram(sample: sample)
        XCTAssertEqual(meter.sampleCount, 3)
        XCTAssertEqual(meter.bins(exposure: 3)[0], 1)
        XCTAssertEqual(meter.bins(exposure: 0)[128], 1)
        XCTAssertEqual(meter.bins(exposure: 0).last, 1)
        XCTAssertEqual(meter.bins(exposure: -2)[240], 1)
        let snapshot = HistogramSnapshot(sample: sample, canvas: sample.size, filmInput: meter)
        let data = try JSONEncoder().encode(snapshot)
        let restored = try JSONDecoder().decode(HistogramSnapshot.self, from: data)
        XCTAssertEqual(restored.histogram(hdr: true, headroom: 4).filmInput, meter)
        XCTAssertEqual(restored.histogram(hdr: false, headroom: 1).filmInput, meter)
        let legacy = HistogramSnapshot(sample: sample, canvas: sample.size)
        let old = try JSONEncoder().encode(legacy)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("filmInput"))
        XCTAssertNil(try JSONDecoder().decode(HistogramSnapshot.self, from: old).hdr.filmInput)
    }
}
