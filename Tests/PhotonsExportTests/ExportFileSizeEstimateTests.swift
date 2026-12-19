import XCTest
import PhotonsCore
@testable import PhotonsExport

/// 787 — pre-export size estimate measured by encoding centre-cropped patches with the real encoder.
final class ExportFileSizeEstimateTests: XCTestCase {

    // MARK: - fixtures

    private func noiseImage(width: Int, height: Int, seed: UInt32 = 0) -> DisplayImage {
        var rgba = [Float16](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                var h = UInt32(truncatingIfNeeded: x) &* 0x9E37_79B1
                h ^= UInt32(truncatingIfNeeded: y) &* 0x85EB_CA77
                h ^= seed &* 0xC2B2_AE3D
                h ^= h >> 16
                h &*= 0x7FEB_352D
                h ^= h >> 15
                rgba[o] = Float16(Double(h & 0xFF) / 255)
                rgba[o + 1] = Float16(Double((h >> 8) & 0xFF) / 255)
                rgba[o + 2] = Float16(Double((h >> 16) & 0xFF) / 255)
                rgba[o + 3] = 1
            }
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 8)
    }

    private func linearFixture(width: Int, height: Int) -> LinearImage {
        var rgba = [Float16](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let u = Float(x) / Float(max(1, width - 1))
                let v = Float(y) / Float(max(1, height - 1))
                rgba[o] = Float16(0.02 + 0.9 * u)
                rgba[o + 1] = Float16(0.03 + 0.8 * v)
                rgba[o + 2] = Float16(0.04 + 0.5 * (u + v) / 2)
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "8")
    }

    /// Independent centre-crop in the test: the same pixels the estimator must be encoding.
    private func centrePatch(_ image: DisplayImage) -> DisplayImage {
        let w = image.width, h = image.height
        let pw = min(512, w), ph = min(512, h)
        let x0 = (w - pw) / 2, y0 = (h - ph) / 2
        var out = [Float16](repeating: 0, count: pw * ph * 4)
        for y in 0..<ph {
            for x in 0..<pw {
                let src = ((y0 + y) * w + (x0 + x)) * 4
                let dst = (y * pw + x) * 4
                for c in 0..<4 { out[dst + c] = image.rgba[src + c] }
            }
        }
        return DisplayImage(width: pw, height: ph, rgba: out, primaries: image.primaries,
                            bitDepth: image.bitDepth, linear: image.linear)
    }

    // MARK: - ① proportional extrapolation

    func testBytesScalesProportionallyWithOutputPixels() throws {
        let image = noiseImage(width: 1024, height: 768)
        let options = ExportOptions(format: .jpeg, quality: 0.85, bitDepth: 8)
        let sample = try XCTUnwrap(try ExportFileSizeEstimate.estimate(images: [image], options: options))
        XCTAssertEqual(sample.patches, 1)
        XCTAssertEqual(sample.sourcePixels, 512 * 512)
        XCTAssertEqual(sample.outputPixels, 1024 * 768)
        XCTAssertGreaterThan(sample.bytes, 0)

        let four = try XCTUnwrap(ExportFileSizeEstimate.bytes(from: sample,
                                                              outputPixels: sample.sourcePixels * 4))
        XCTAssertLessThanOrEqual(abs(four - sample.bytes * 4), 1,
                                 "4× pixels must extrapolate to 4× sampled bytes (±1 rounding)")
        XCTAssertNil(ExportFileSizeEstimate.bytes(from: sample, outputPixels: 0))
        XCTAssertNil(ExportFileSizeEstimate.bytes(from: sample, outputPixels: -8))
        XCTAssertNil(ExportFileSizeEstimate.bytes(
            from: ExportSizeSample(bytes: 0, sourcePixels: 100, outputPixels: 100, patches: 1),
            outputPixels: 100))
        print("787 extrapolate · sample.bytes \(sample.bytes) · 4× \(four) · source \(sample.sourcePixels) px")
    }

    // MARK: - ② at most three patches, long edge 512

    func testSamplesOnlyFirstThreeImagesWithCentrePatches() throws {
        let sizes = [(700, 500), (300, 200), (1024, 768), (80, 60), (600, 600)]
        let images = sizes.enumerated().map { index, size in
            noiseImage(width: size.0, height: size.1, seed: UInt32(index + 1) * 977)
        }
        let sample = try XCTUnwrap(try ExportFileSizeEstimate.estimate(
            images: images, options: ExportOptions(format: .jpeg, quality: 0.8, bitDepth: 8)))
        XCTAssertEqual(sample.patches, 3)
        let expectedPixels = sizes.prefix(3).reduce(0) { sum, size in
            sum + min(512, size.0) * min(512, size.1)
        }
        XCTAssertEqual(sample.sourcePixels, expectedPixels)
        XCTAssertEqual(sample.outputPixels, sizes.reduce(0) { $0 + $1.0 * $1.1 })
        print("787 patches · \(sample.patches) · sourcePixels \(sample.sourcePixels) (expected \(expectedPixels))")
    }

    /// ②b — a patch is the centre crop, not another region: a uniform frame with a bright border must
    /// give the same bytes as its centre-only twin.
    func testPatchIsTakenFromTheCentre() throws {
        let w = 700, h = 500
        var rgba = [Float16](repeating: 0.4, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let inside = abs(x - w / 2) < 256 && abs(y - h / 2) < 250
                let v = Float16(inside ? 0.4 : 0.05)
                rgba[o] = v; rgba[o + 1] = v; rgba[o + 2] = v; rgba[o + 3] = 1
            }
        }
        let framed = DisplayImage(width: w, height: h, rgba: rgba,
                                  primaries: .displayP3, bitDepth: 8)
        let centre = centrePatch(framed)
        let options = ExportOptions(format: .png, bitDepth: 8)
        let sample = try XCTUnwrap(try ExportFileSizeEstimate.estimate(images: [framed], options: options))
        let expected = try Exporter.data(centre, options: options).count
        XCTAssertEqual(sample.bytes, expected)
    }

    // MARK: - ③ the real encoder is used

    func testBytesComeFromTheRealEncoderForEachOptionSet() throws {
        let images = [noiseImage(width: 640, height: 480, seed: 11),
                      noiseImage(width: 320, height: 240, seed: 29)]
        let jpegOptions = ExportOptions(format: .jpeg, quality: 0.95, bitDepth: 8)
        let pngOptions = ExportOptions(format: .png, quality: 0.95, bitDepth: 16)

        let jpeg = try XCTUnwrap(try ExportFileSizeEstimate.estimate(images: images, options: jpegOptions))
        let png = try XCTUnwrap(try ExportFileSizeEstimate.estimate(images: images, options: pngOptions))
        XCTAssertLessThan(jpeg.bytes, png.bytes,
                          "JPEG q95 8-bit must be smaller than lossless PNG 16-bit on the same patches")

        func directSum(_ options: ExportOptions) throws -> Int {
            var total = 0
            for image in images.prefix(3) {
                total += try Exporter.data(centrePatch(image), options: options).count
            }
            return total
        }
        XCTAssertEqual(jpeg.bytes, try directSum(jpegOptions))
        XCTAssertEqual(png.bytes, try directSum(pngOptions))
        print("787 encoder · jpeg \(jpeg.bytes) B · png16 \(png.bytes) B")
    }

    func testEstimateTimingForThreePatches() throws {
        let images = (0..<3).map { noiseImage(width: 512, height: 512, seed: UInt32($0 + 3) * 131) }
        let options = ExportOptions(format: .jpeg, quality: 0.85, bitDepth: 8)
        let started = CFAbsoluteTimeGetCurrent()
        let sample = try XCTUnwrap(try ExportFileSizeEstimate.estimate(images: images, options: options))
        let elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000
        XCTAssertEqual(sample.patches, 3)
        print(String(format: "787 timing · 3×512² JPEG q0.85 · %.1f ms · %d bytes",
                     elapsed, sample.bytes))
    }

    // MARK: - ④ HDR path

    func testHDREstimateIsNonNil() throws {
        let linear = linearFixture(width: 128, height: 96)
        let pixels = LinearPixels(width: linear.width, height: linear.height,
                                  rgba: linear.rgba, primaries: .displayP3)
        let pq = DisplayImage(width: linear.width, height: linear.height, rgba: linear.rgba,
                              primaries: .displayP3, bitDepth: 16, linear: pixels)
        let pqOptions = ExportOptions(format: .png, quality: 0.9, bitDepth: 16,
                                      hdr: HDRExport(enabled: true, kind: .pq))
        let pqSample = try XCTUnwrap(try ExportFileSizeEstimate.estimate(images: [pq], options: pqOptions))
        XCTAssertEqual(pqSample.patches, 1)
        XCTAssertGreaterThan(pqSample.bytes, 0)

        let sdrBase = pixels.displaySDR(bitDepth: 8, toneMap: .global)
        let gainMapOptions = ExportOptions(format: .jpeg, quality: 0.85, bitDepth: 8,
                                           hdr: HDRExport(enabled: true, kind: .gainMap))
        let gainMapSample = try XCTUnwrap(try ExportFileSizeEstimate.estimate(images: [sdrBase],
                                                                              options: gainMapOptions))
        XCTAssertEqual(gainMapSample.patches, 1)
        XCTAssertGreaterThan(gainMapSample.bytes, 0)
        print("787 HDR · pq png16 \(pqSample.bytes) B · gainMap jpeg \(gainMapSample.bytes) B")
    }

    // MARK: - ⑤ failure falls back to nil

    func testUnencodableInputReturnsNilInsteadOfThrowing() {
        let image = noiseImage(width: 64, height: 64)
        XCTAssertNil(try ExportFileSizeEstimate.estimate(images: [], options: ExportOptions()))
        XCTAssertNil(try ExportFileSizeEstimate.estimate(
            images: [image], options: ExportOptions(format: .jpeg, bitDepth: 4)),
            "an illegal encoder option must make the estimate nil, never throw")
    }

    // MARK: - ⑥ text formatting

    func testTextFormattingMatchesSheetByteThresholds() {
        let mb = ExportFileSizeEstimate.text(forBytes: 2_411_724)
        XCTAssertTrue(mb.hasPrefix("≈ "))
        XCTAssertTrue(mb.contains("2.3 MB"), mb)
        let kb = ExportFileSizeEstimate.text(forBytes: 850_000)
        XCTAssertTrue(kb.hasPrefix("≈ "))
        // Same binary thresholds as the sheet's post-export byteText (1024 B/KB, 1 048 576 B/MB).
        XCTAssertTrue(kb.contains("830 KB"), kb)
        XCTAssertEqual(ExportFileSizeEstimate.text(forBytes: 512), "≈ 512 B")
    }
}
