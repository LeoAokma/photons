import XCTest
import CoreGraphics
import ImageIO
import PhotonsCore
@testable import PhotonsExport

/// 641 — output sharpening: USM on display-referred pixels, opt-in preset field, and export hook.
final class ExportSharpening641Tests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-sharp641-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - fixtures

    private func flatImage(width: Int, height: Int,
                           pixel: (Int, Int) -> Double) -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v = Float16(pixel(x, y))
                let o = (y * width + x) * 4
                rgba[o] = v
                rgba[o + 1] = v
                rgba[o + 2] = v
                rgba[o + 3] = 1
            }
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 8)
    }

    private func value(_ image: DisplayImage, x: Int, y: Int, c: Int) -> Double {
        Double(image.rgba[(y * image.width + x) * 4 + c])
    }

    private func maxAbsDiff(_ a: DisplayImage, _ b: DisplayImage) -> Double {
        var maxDiff = 0.0
        for i in 0..<a.rgba.count {
            maxDiff = max(maxDiff, abs(Double(a.rgba[i]) - Double(b.rgba[i])))
        }
        return maxDiff
    }

    // MARK: - 1. identity

    func testZeroAmountIsByteIdentical() {
        let w = 16, h = 8
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        var linear = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                rgba[o] = Float16(Double(x) / Double(w))
                rgba[o + 1] = Float16(Double(y) / Double(h))
                rgba[o + 2] = Float16(0.25)
                rgba[o + 3] = Float16(1)
                linear[o] = Float16(0.1)
                linear[o + 1] = Float16(0.2)
                linear[o + 2] = Float16(0.3)
                linear[o + 3] = Float16(1)
            }
        }
        let image = DisplayImage(width: w, height: h, rgba: rgba,
                                 primaries: .displayP3, bitDepth: 8,
                                 linear: LinearPixels(width: w, height: h, rgba: linear,
                                                      primaries: .displayP3))
        let out = ExportSharpening.apply(image, .identity)
        XCTAssertEqual(out.rgba.count, image.rgba.count)
        for i in 0..<image.rgba.count {
            XCTAssertEqual(out.rgba[i].bitPattern, image.rgba[i].bitPattern, "rgba[\(i)]")
        }
        let outLinear = out.linear
        let inLinear = image.linear
        XCTAssertEqual(outLinear == nil, inLinear == nil)
        if let outLinear, let inLinear {
            for i in 0..<inLinear.rgba.count {
                XCTAssertEqual(outLinear.rgba[i].bitPattern, inLinear.rgba[i].bitPattern,
                               "linear[\(i)]")
            }
        }
        XCTAssertEqual(out.primaries, image.primaries)
        XCTAssertEqual(out.bitDepth, image.bitDepth)

        // nil companion stays nil too
        let bare = DisplayImage(width: w, height: h, rgba: rgba,
                                primaries: .displayP3, bitDepth: 8)
        let bareOut = ExportSharpening.apply(bare, .identity)
        XCTAssertNil(bareOut.linear)
        print("641.1 identity · \(out.rgba.count) halfs bit-identical · linear preserved")
    }

    // MARK: - 2. unsharp edge contrast + bounded halo

    func testUnsharpIncreasesEdgeContrastWithBoundedHalo() {
        let w = 64, h = 32
        let image = flatImage(width: w, height: h) { x, _ in x < 32 ? 0.2 : 0.8 }
        let out = ExportSharpening.apply(image,
                                         OutputSharpening(amount: 100, radius: 1.0, masking: 0))
        let left = value(out, x: 31, y: 16, c: 0)
        let right = value(out, x: 32, y: 16, c: 0)
        print(String(format: "641.2 edge · x=31 %.5f (< 0.2) · x=32 %.5f (> 0.8)",
                     left, right))
        XCTAssertLessThan(left, 0.2, "inner side of edge must be pushed down")
        XCTAssertGreaterThan(right, 0.8, "inner side of edge must be pushed up")

        var maxFar = 0.0
        var alphaBad = 0
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    let v = value(out, x: x, y: y, c: c)
                    XCTAssertTrue(v >= 0 && v <= 1, "value out of range at \(x),\(y)")
                    if x < 32 - 4 || x >= 32 + 4 {
                        maxFar = max(maxFar, abs(v - value(image, x: x, y: y, c: c)))
                    }
                }
                if out.rgba[(y * w + x) * 4 + 3].bitPattern != image.rgba[(y * w + x) * 4 + 3].bitPattern {
                    alphaBad += 1
                }
            }
        }
        var line = "641.2 row y=16 x=28…36 R:"
        for x in 28...36 {
            line += String(format: " %.5f", value(out, x: x, y: 16, c: 0))
        }
        print(line)
        print(String(format: "641.2 far max|Δ| %.8f · alpha changed %d", maxFar, alphaBad))
        XCTAssertLessThanOrEqual(maxFar, 1e-6, "σ=1 support is ±3 px, outside must be untouched")
        XCTAssertEqual(alphaBad, 0, "alpha must stay unchanged")
        XCTAssertEqual(out.primaries, image.primaries)
        XCTAssertEqual(out.bitDepth, image.bitDepth)
    }

    // MARK: - 3. masking suppresses low contrast, keeps real edges

    func testMaskingSuppressesLowContrastSharpening() {
        let w = 64, h = 32
        let low = flatImage(width: w, height: h) { x, _ in x < 32 ? 0.498 : 0.502 }
        let noMask = ExportSharpening.apply(low,
                                            OutputSharpening(amount: 100, radius: 1.0,
                                                             masking: 0))
        let masked = ExportSharpening.apply(low,
                                            OutputSharpening(amount: 100, radius: 1.0,
                                                             masking: 100))
        let d0 = maxAbsDiff(low, noMask)
        let d100 = maxAbsDiff(low, masked)
        print(String(format: "641.3 low-contrast max|Δ| masking0 %.8f · masking100 %.8f",
                     d0, d100))
        XCTAssertGreaterThan(d0, 0)
        XCTAssertTrue(d100 < 0.25 * d0 || d100 < 1e-4,
                      "masking 100 must suppress low contrast: \(d100) vs \(d0)")

        let hard = flatImage(width: w, height: h) { x, _ in x < 32 ? 0.2 : 0.8 }
        let hardMasked = ExportSharpening.apply(hard,
                                                OutputSharpening(amount: 100, radius: 1.0,
                                                                 masking: 100))
        let dHard = maxAbsDiff(hard, hardMasked)
        print(String(format: "641.3 hard-edge masking100 max|Δ| %.8f", dHard))
        XCTAssertGreaterThan(dHard, 0.01, "masking must not turn off a real edge")
    }

    // MARK: - 4. preset key only when active

    func testPresetRoundTripWritesKeyOnlyWhenActive() throws {
        var preset = ExportPreset(format: .jpeg)
        let defaultJSON = String(decoding: try preset.data(), as: UTF8.self)
        XCTAssertFalse(defaultJSON.contains("outputSharpening"),
                       "default identity must not write the key")

        preset.outputSharpening = OutputSharpening(amount: 80, radius: 1.2, masking: 30)
        let activeJSON = String(decoding: try preset.data(), as: UTF8.self)
        XCTAssertTrue(activeJSON.contains("outputSharpening"))
        let decoded = try JSONDecoder().decode(ExportPreset.self, from: try preset.data())
        XCTAssertEqual(decoded.outputSharpening, preset.outputSharpening)
        XCTAssertEqual(decoded, preset)

        let legacy = Data("""
        {
          "format" : "jpeg",
          "quality" : 0.92,
          "watermarkText" : "WM",
          "watermarkPosition" : "topLeft",
          "watermarkOpacity" : 50
        }
        """.utf8)
        let old = try JSONDecoder().decode(ExportPreset.self, from: legacy)
        XCTAssertEqual(old.outputSharpening, .identity)
        XCTAssertFalse(String(decoding: try old.data(), as: UTF8.self)
            .contains("outputSharpening"))
        print("641.4 preset · default omits key · active round-trips · legacy decodes identity")
    }

    // MARK: - 5. batch export hook

    func testBatchExportWithSharpeningChangesBytesDefaultDoesNot() throws {
        let image = flatImage(width: 64, height: 32) { x, _ in x < 32 ? 0.2 : 210.0 / 255.0 }
        let base = ExportPreset(format: .png, bitDepth: 8, colorSpace: .displayP3,
                                sizingMode: .original, metadataLevel: .none)
        let defaultDir = scratch.appendingPathComponent("default", isDirectory: true)
        let sharpDir = scratch.appendingPathComponent("sharp", isDirectory: true)
        try FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sharpDir, withIntermediateDirectories: true)

        let defaultReport = BatchExporter.run(items: [ExportItem(id: "i", name: "p")],
                                              preset: base, outputDirectory: defaultDir,
                                              render: { _, _ in image })
        let defaultURL = try XCTUnwrap(defaultReport.written.first?.fileURL)
        let referenceURL = defaultDir.appendingPathComponent("reference.png")
        try Exporter.write(image, to: referenceURL, options: base.exportOptions,
                           metadata: ExportMetadataContext(level: .none))
        let defaultData = try Data(contentsOf: defaultURL)
        let referenceData = try Data(contentsOf: referenceURL)
        XCTAssertEqual(defaultData, referenceData,
                       "identity path must equal the untouched encoder path byte for byte")

        var sharpPreset = base
        sharpPreset.outputSharpening = OutputSharpening(amount: 100, radius: 1.0, masking: 0)
        let sharpReport = BatchExporter.run(items: [ExportItem(id: "i", name: "p")],
                                            preset: sharpPreset, outputDirectory: sharpDir,
                                            render: { _, _ in image })
        let sharpURL = try XCTUnwrap(sharpReport.written.first?.fileURL)
        let sharpData = try Data(contentsOf: sharpURL)
        XCTAssertNotEqual(sharpData, defaultData, "active sharpening must change the file")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(sharpURL as CFURL, nil))
        XCTAssertNotNil(CGImageSourceCreateImageAtIndex(source, 0, nil),
                        "sharpened PNG must decode through ImageIO")
        print("641.5 batch · default == reference \(defaultData.count) B · sharpened "
              + "\(sharpData.count) B (differs, readable)")
    }
}
