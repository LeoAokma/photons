import XCTest
import CoreGraphics
import Metal
import ImageIO
import PhotonsCore
@testable import PhotonsExport

/// 800 — F143/F145/F4: SDR export tags must match S4's sRGB OETF, and every export entry must
/// carry the picture's `HighlightCeiling.current` (with CLI `--ceiling` as the explicit override).
final class ExportTagAudit800Tests: XCTestCase {

    private var savedEV: Double!

    override func setUp() {
        super.setUp()
        savedEV = HighlightCeiling.currentEV
    }

    override func tearDown() {
        HighlightCeiling.setEV(savedEV)
        super.tearDown()
    }

    // MARK: - tags

    private func linearValue(_ cs: CGColorSpace?, code: Double = 0.5) throws -> Double {
        let cs = try XCTUnwrap(cs)
        let linear = try XCTUnwrap(CGColorSpace(name: CGColorSpace.linearSRGB))
        let color = try XCTUnwrap(CGColor(colorSpace: cs, components: [CGFloat(code), CGFloat(code),
                                                                       CGFloat(code), 1]))
        let out = try XCTUnwrap(color.converted(to: linear, intent: .defaultIntent, options: nil))
        return Double(try XCTUnwrap(out.components)[0])
    }

    func testThreeSDRTagsAreTheS4SRGBTransfer() throws {
        let sRGB = try XCTUnwrap(HDREncoding.sdrColorSpace(for: .sRGB))
        let p3 = try XCTUnwrap(HDREncoding.sdrColorSpace(for: .displayP3))
        let r2020 = try XCTUnwrap(HDREncoding.sdrColorSpace(for: .rec2020))
        XCTAssertEqual(sRGB.name as String?, "kCGColorSpaceSRGB")
        XCTAssertEqual(p3.name as String?, "kCGColorSpaceDisplayP3")
        XCTAssertEqual(r2020.name as String?, "kCGColorSpaceITUR_2020_sRGBGamma")

        let linear = try linearValue(sRGB)
        XCTAssertEqual(linear, 0.214041, accuracy: 1e-5)
        XCTAssertEqual(try linearValue(p3), linear, accuracy: 1e-5)
        XCTAssertEqual(try linearValue(r2020), linear, accuracy: 1e-5)

        XCTAssertEqual(Exporter.colorSpace(for: .sRGB)?.name as String?, "kCGColorSpaceSRGB")
        XCTAssertEqual(Exporter.colorSpace(for: .displayP3)?.name as String?, "kCGColorSpaceDisplayP3")
        XCTAssertEqual(Exporter.colorSpace(for: .rec2020)?.name as String?,
                       "kCGColorSpaceITUR_2020_sRGBGamma")
        XCTAssertEqual(try linearValue(Exporter.colorSpace(for: .rec2020)), linear, accuracy: 1e-5)
    }

    func testPlainSDRExportsCarryTheCorrectProfile() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-tag800-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        func write(primaries: OutputPrimaries, name: String) throws -> URL {
            let w = 8, h = 8
            var rgba = [Float16](repeating: 0, count: w * h * 4)
            for i in 0..<(w * h) {
                rgba[i * 4] = 0.2; rgba[i * 4 + 1] = 0.4
                rgba[i * 4 + 2] = 0.6; rgba[i * 4 + 3] = 1
            }
            let image = DisplayImage(width: w, height: h, rgba: rgba,
                                     primaries: primaries, bitDepth: 16)
            let url = scratch.appendingPathComponent(name)
            try Exporter.write(image, to: url,
                               options: ExportOptions(format: .tiff, bitDepth: 16),
                               metadata: ExportMetadataContext(level: .none))
            return url
        }

        let cases: [(OutputPrimaries, String, String)] = [
            (.sRGB, "sRGB IEC61966-2.1", "kCGColorSpaceSRGB"),
            (.displayP3, "Display P3", "kCGColorSpaceDisplayP3"),
            (.rec2020, "Rec. ITU-R BT.2020-1; sRGB Gamma", "kCGColorSpaceITUR_2020_sRGBGamma"),
        ]
        for (primaries, profile, space) in cases {
            let url = try write(primaries: primaries, name: "\(primaries.rawValue).tif")
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                                        as? [CFString: Any])
            XCTAssertEqual(props[kCGImagePropertyProfileName] as? String, profile,
                           "\(primaries.rawValue) profile")
            let ci = try XCTUnwrap(CIImage(contentsOf: url))
            XCTAssertEqual(ci.colorSpace?.name as String?, space, "\(primaries.rawValue) space")
        }
    }

    // MARK: - ceiling

    func testExportDisplayOptionsReadCurrentCeilingAndAllowOverride() {
        HighlightCeiling.setEV(0)
        let narrow = ExportDisplayOptions.make(primaries: .sRGB, bitDepth: 16,
                                               linearOutput: true)
        XCTAssertEqual(narrow.highlightCeiling, 1.0, accuracy: 1e-12)
        XCTAssertEqual(narrow.headroom, 1)
        XCTAssertEqual(narrow.bitDepth, 16)
        XCTAssertTrue(narrow.linearOutput)
        XCTAssertEqual(narrow.primaries, .sRGB)

        HighlightCeiling.setEV(4)
        let wide = ExportDisplayOptions.make(primaries: .sRGB, bitDepth: 16,
                                             linearOutput: true)
        XCTAssertEqual(wide.highlightCeiling, 16.0, accuracy: 1e-12)
        XCTAssertNotEqual(narrow.keyString, wide.keyString)

        let override = ExportDisplayOptions.make(primaries: .displayP3, bitDepth: 8, ceiling: 2.5)
        XCTAssertEqual(override.highlightCeiling, 2.5, accuracy: 1e-12)
        XCTAssertEqual(override.headroom, 1)
        XCTAssertFalse(override.linearOutput)
    }

    private func renderPeak(prefEV: Double) throws -> Double {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        HighlightCeiling.setEV(prefEV)
        let w = 64, h = 32
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v = Float16(x < w / 2 ? 8.0 : 0.1)
                let o = (y * w + x) * 4
                rgba[o] = v; rgba[o + 1] = v; rgba[o + 2] = v; rgba[o + 3] = 1
            }
        }
        let image = LinearImage(width: w, height: h, rgba: rgba,
                                colorSpace: "extendedLinearSRGB", decoderVersion: "tag800")
        let graph = try RenderGraph(input: RenderInput(image: image, identity: "tag800-\(prefEV)"),
                                    textureRetention: .none)
        defer { graph.releaseAllTextures() }
        let display = ExportDisplayOptions.make(primaries: .sRGB, bitDepth: 16,
                                                linearOutput: true)
        let out = try XCTUnwrap(try graph.render(.neutral, options: RenderOptions(
            canvas: nil, scale: 1, display: display, useCache: false, wantsPixels: true)).display)
        return GainMapHEIC.peak(of: LinearPixels(out))
    }

    func testExportRenderHonoursTheCurrentCeiling() throws {
        let narrow = try renderPeak(prefEV: 0)
        let wide = try renderPeak(prefEV: 4)
        print(String(format: "800 ceiling probe · +0 EV peak %.4f · +4 EV peak %.4f",
                     narrow, wide))
        XCTAssertLessThanOrEqual(narrow, 1.0 * (1 + 1.0 / 2048.0),
                                 "export at +0 EV must stop at linear 1.0")
        XCTAssertGreaterThan(wide, 7.5, "export at +4 EV must keep the 8.0 highlight")
    }

    /// The UI sheet and the CLI batch renderer both construct their S4 options through the one
    /// helper, with no bare `DisplayOptions(...)` left behind; the CLI takes `--ceiling` if given.
    func testEveryExportEntryUsesTheSharedBuilderAndCLICeilingOverride() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let ui = try String(contentsOf: root.appendingPathComponent("Sources/PhotonsUI/ExportSheet.swift"),
                            encoding: .utf8)
        let cli = try String(contentsOf: root.appendingPathComponent("Sources/photonsctl/export.swift"),
                             encoding: .utf8)
        func occurrences(_ needle: String, in text: String) -> Int {
            text.components(separatedBy: needle).count - 1
        }
        XCTAssertEqual(occurrences("ExportDisplayOptions.make", in: ui), 3)
        XCTAssertEqual(occurrences("DisplayOptions(", in: ui), 0)
        XCTAssertEqual(occurrences("ExportDisplayOptions.make", in: cli), 2)
        XCTAssertEqual(occurrences("DisplayOptions(", in: cli), 0)
        XCTAssertTrue(cli.contains(#"a.value("--ceiling")"#))
    }
}
