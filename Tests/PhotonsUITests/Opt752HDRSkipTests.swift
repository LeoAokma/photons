import XCTest
import Foundation
import CryptoKit
import PhotonsCore
import PhotonsExport
@testable import PhotonsUI

/// 752 — UI 的 HLG/PQ 导出不再调用 `displaySDR(.global)` 生成会被丢弃的 SDR base。
/// 对真实 RAW 小图断言返回的 DisplayImage 带 linear、rgba = linear（非经 OETF 的 SDR），
/// 且与旧式 `displaySDR` 路径经 `Exporter.write` 的输出整文件字节相同。
final class Opt752UIHDRSkipTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-opt752-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private static func fixtureURL() throws -> URL {
        let candidates: [String] = [
            ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"],
            NSString(string: "~/Desktop/test/L1030433.dng").expandingTildeInPath as String,
            repoRoot.appendingPathComponent("Tests/Fixtures/hdr-bracket-a.dng").path,
        ].compactMap { $0 }
        for c in candidates where FileManager.default.isReadableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        throw XCTSkip("no RAW fixture; set PHOTONS_TEST_RAW")
    }

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func preset(format: ExportFormat, kind: HDRKind,
                        primaries: OutputPrimaries) throws -> ExportPreset {
        try ExportPreset(format: format, longEdge: 320, quality: 1.0, bitDepth: 16,
                         colorSpace: primaries, hdrKind: kind,
                         sizingMode: .longEdge, noUpscale: true,
                         metadataLevel: .none,
                         watermarkText: "WM", watermarkPosition: .bottomRight,
                         watermarkOpacity: 60,
                         outputSharpening: OutputSharpening(amount: 80, radius: 1.2,
                                                            masking: 15))
            .validated()
    }

    private func postProcess(_ image: DisplayImage, preset: ExportPreset) -> DisplayImage {
        var out = image
        if preset.outputSharpening.isActive {
            out = ExportSharpening.apply(out, preset.outputSharpening)
        }
        if let plan = Watermark.plan(for: out.size, text: preset.watermarkText,
                                     position: preset.watermarkPosition,
                                     opacity: preset.watermarkOpacity) {
            let blendLinear = preset.hdrKind == .pq || preset.hdrKind == .hlg
            out = Watermark.apply(out, plan, blendLinear: blendLinear)
        }
        return out
    }

    private func write(_ image: DisplayImage, preset: ExportPreset, name: String) throws -> String {
        let url = scratch.appendingPathComponent(name)
        try Exporter.write(image, to: url, options: preset.exportOptions)
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func sameBits(_ a: [Float16], _ b: [Float16]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.bitPattern == $1.bitPattern }
    }

    func testUIRendererSkipsDisplaySDRForHLGAndPQWithIdenticalOutput() throws {
        let url = try Self.fixtureURL()
        let item = ExportItem(id: "opt752-ui", name: "opt752-ui",
                              edit: .neutral, sourceURL: url)
        let cases: [(ExportFormat, HDRKind, OutputPrimaries)] = [
            (.png, .hlg, .displayP3),
            (.tiff, .pq, .sRGB),
        ]
        for (format, kind, primaries) in cases {
            let preset = try preset(format: format, kind: kind, primaries: primaries)
            let newImage = try UIExportRenderer.render(item: item, preset: preset, native: nil)

            let linear = try XCTUnwrap(newImage.linear, "\(kind.rawValue): linear companion missing")
            XCTAssertEqual(newImage.width, linear.width)
            XCTAssertEqual(newImage.height, linear.height)
            XCTAssertEqual(newImage.rgba.count, newImage.width * newImage.height * 4)
            XCTAssertEqual(linear.rgba.count, newImage.width * newImage.height * 4)
            XCTAssertEqual(newImage.primaries, primaries)
            XCTAssertEqual(newImage.bitDepth, preset.effectiveBitDepth)
            XCTAssertTrue(sameBits(newImage.rgba, linear.rgba),
                          "\(kind.rawValue): UI renderer must not run displaySDR on the discarded base")

            let t0 = CFAbsoluteTimeGetCurrent()
            let oldImage = LinearPixels(width: linear.width, height: linear.height,
                                        rgba: linear.rgba, primaries: linear.primaries)
                .displaySDR(bitDepth: preset.effectiveBitDepth, toneMap: .global)
            let sdrSeconds = CFAbsoluteTimeGetCurrent() - t0
            XCTAssertFalse(sameBits(oldImage.rgba, linear.rgba),
                           "\(kind.rawValue): old displaySDR base should differ from the linear frame")

            let oldOut = postProcess(oldImage, preset: preset)
            let newOut = postProcess(newImage, preset: preset)
            let label = "\(format.rawValue)-\(kind.rawValue)-\(primaries.rawValue)"
            let oldSHA = try write(oldOut, preset: preset, name: "old-\(label).\(format.fileExtension)")
            let newSHA = try write(newOut, preset: preset, name: "new-\(label).\(format.fileExtension)")
            XCTAssertEqual(newSHA, oldSHA,
                           "\(label): UI HLG/PQ output differs from the old displaySDR path")
            print(String(format: "752 UI %@ · sha %@ · displaySDR avoided %.1f ms · %dx%d",
                         label, String(newSHA.prefix(16)), sdrSeconds * 1000,
                         newImage.width, newImage.height))
        }
    }
}
