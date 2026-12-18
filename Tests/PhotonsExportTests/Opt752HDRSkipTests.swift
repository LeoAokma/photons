import XCTest
import Foundation
import CryptoKit
import PhotonsCore
@testable import PhotonsExport

/// 752 — HLG/PQ 导出只需要 linear 帧；旧法先做一次 SDR 渲染再渲染 linear，新法只做 linear。
/// 这里对同一张真实 RAW 小图分别走两条路，经过输出锐化 + 线性水印后写 HLG/PQ 容器，
/// 比较整文件字节 SHA-256 完全相同。
final class Opt752HDRSkipTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-opt752-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - fixture / renderers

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

    private func decode(_ url: URL, preset: ExportPreset, edit: EditModel)
        throws -> (image: LinearImage, scale: Double, decodeScale: Float) {
        let decoder = try RAWDecoder()
        let probe = try decoder.probe(url)
        let native = ImageSize(width: probe.nativeWidth, height: probe.nativeHeight)
        let content = edit.geometry.outputPixels(in: native)
        let scale = preset.renderScale(content: content)
        let decodeScale = DecodeScaleLadder.rung(atLeast: scale)
        let inputs = edit.decodeInputs
        let image = try decoder.decode(url, options: DecodeOptions(
            decoderVersion: inputs.decoderVersion,
            decoderVersionPolicy: inputs.decoderVersionPolicy,
            decoderStoredVersion: inputs.decoderStoredVersion,
            decoderResolvedVersion: inputs.decoderResolvedVersion,
            scale: decodeScale,
            whiteBalance: inputs.whiteBalance,
            detail: inputs.detail))
        return (image, scale, decodeScale)
    }

    /// `skipSDR == false` is the pre-752 renderer (SDR render + readback, then linear render).
    /// `skipSDR == true` is the 752 renderer (linear render only, reused as the unused SDR base).
    private func render(decoded: LinearImage, url: URL, edit: EditModel,
                        preset: ExportPreset, scale: Double, decodeScale: Float,
                        skipSDR: Bool) throws -> DisplayImage {
        let identity = "opt752|\(url.lastPathComponent)|v\(decoded.decoderVersion)"
            + String(format: "|s%.4f", decodeScale)
        let graph = try RenderGraph(
            input: RenderInput(image: decoded, identity: identity, sourceURL: url,
                               whiteBalance: edit.decodeInputs.whiteBalance),
            textureRetention: .none)
        defer { graph.releaseAllTextures() }
        let renderScale = scale / Double(decodeScale)
        let linearOptions = RenderOptions(
            canvas: nil, scale: renderScale,
            display: DisplayOptions(primaries: preset.colorSpace, bitDepth: 16,
                                    headroom: 1, linearOutput: true),
            useCache: false, wantsPixels: true)
        if skipSDR {
            guard let linear = try graph.render(edit, options: linearOptions).display else {
                throw BatchExportError.noPixels("opt752")
            }
            return DisplayImage(width: linear.width, height: linear.height,
                                rgba: linear.rgba,
                                primaries: linear.primaries,
                                bitDepth: preset.effectiveBitDepth,
                                linear: LinearPixels(linear))
        }
        let sdrOptions = RenderOptions(
            canvas: nil, scale: renderScale,
            display: DisplayOptions(primaries: preset.colorSpace,
                                    bitDepth: preset.effectiveBitDepth, headroom: 1),
            useCache: false, wantsPixels: true)
        guard let pixels = try graph.render(edit, options: sdrOptions).display else {
            throw BatchExportError.noPixels("opt752")
        }
        guard preset.isHDR else { return pixels }
        guard let linear = try graph.render(edit, options: linearOptions).display else {
            throw BatchExportError.noPixels("opt752")
        }
        return pixels.withLinear(LinearPixels(linear))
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

    // MARK: - 1. exact old vs new bytes

    func testHLGAndPQOutputBytesMatchOldSDRFirstPath() throws {
        let url = try Self.fixtureURL()
        let edit = EditModel.neutral
        let cases: [(ExportFormat, HDRKind, OutputPrimaries)] = [
            (.png, .hlg, .sRGB),
            (.png, .pq, .displayP3),
            (.tiff, .hlg, .rec2020),
            (.tiff, .pq, .displayP3),
        ]
        for (format, kind, primaries) in cases {
            let preset = try preset(format: format, kind: kind, primaries: primaries)
            let (decoded, scale, decodeScale) = try decode(url, preset: preset, edit: edit)

            let t0 = CFAbsoluteTimeGetCurrent()
            let oldImage = try render(decoded: decoded, url: url, edit: edit,
                                      preset: preset, scale: scale, decodeScale: decodeScale,
                                      skipSDR: false)
            let tOld = CFAbsoluteTimeGetCurrent() - t0

            let t1 = CFAbsoluteTimeGetCurrent()
            let newImage = try render(decoded: decoded, url: url, edit: edit,
                                      preset: preset, scale: scale, decodeScale: decodeScale,
                                      skipSDR: true)
            let tNew = CFAbsoluteTimeGetCurrent() - t1

            XCTAssertNotNil(newImage.linear, "\(format.rawValue)+\(kind.rawValue): linear nil")
            XCTAssertEqual(newImage.rgba.count, newImage.width * newImage.height * 4)
            XCTAssertEqual(newImage.linear?.rgba.count, newImage.width * newImage.height * 4)
            XCTAssertEqual(newImage.primaries, primaries)
            XCTAssertEqual(newImage.bitDepth, preset.effectiveBitDepth)

            let oldOut = postProcess(oldImage, preset: preset)
            let newOut = postProcess(newImage, preset: preset)
            let label = "\(format.rawValue)-\(kind.rawValue)-\(primaries.rawValue)"
            let oldSHA = try write(oldOut, preset: preset, name: "old-\(label).\(format.fileExtension)")
            let newSHA = try write(newOut, preset: preset, name: "new-\(label).\(format.fileExtension)")

            XCTAssertEqual(newSHA, oldSHA,
                           "\(label): new output bytes differ from SDR-first path")
            print(String(format: "752 backend %@ · sha %@ · old %.1f ms new %.1f ms",
                         label, String(newSHA.prefix(16)), tOld * 1000, tNew * 1000))
        }
    }

    // MARK: - 2. CLI source uses the same skip criterion

    func testCLISkipsSDRRenderOnlyForHLGAndPQ() throws {
        let sourceURL = Self.repoRoot.appendingPathComponent("Sources/photonsctl/export.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertTrue(source.contains(
            "if preset.isHDR && (preset.hdrKind == .hlg || preset.hdrKind == .pq)"),
            "CLI export.swift must skip the discarded SDR render for both HLG and PQ")
        XCTAssertTrue(source.contains("return DisplayImage(width: linear.width, height: linear.height,"),
                      "CLI skip path must return the linear frame as the DisplayImage")
    }
}
