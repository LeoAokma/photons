import XCTest
import Foundation
import PhotonsCore
import PhotonsExport
@testable import PhotonsUI

/// 774 — the export renderers reuse `decodeDetailed`'s `lensProfile` instead of letting
/// `RenderInput.init` read the lens profile from the file a second time.
///
/// The new path (`decodeDetailed` + `RenderInput(lensProfile: outcome.lensProfile)`) must be
/// byte-identical to the old path (`decode` + `RenderInput` without a profile, which re-parses the
/// file). On a RAW with its own per-plane warp the reversed gate is checked too: passing a wrong
/// profile changes the pixels, so the equivalence assertion would catch a regression.
final class Opt774LensProfilePassTests: XCTestCase {

    // MARK: - 1. source guard: both exporters reuse the decode outcome

    func testBothExportersUseDecodeDetailedAndPassTheOutcomeProfile() throws {
        let sources = [Self.exportSheetSource, Self.cliExportSource]
        XCTAssertEqual(sources.count, 2)
        for url in sources {
            let source = try String(contentsOf: url, encoding: .utf8)
            let name = url.lastPathComponent
            XCTAssertTrue(source.contains("decoder.decodeDetailed(url"),
                          "\(name): export must call decodeDetailed to keep the lens profile")
            XCTAssertTrue(source.contains("let decoded = outcome.image"),
                          "\(name): export must keep using outcome.image")
            XCTAssertTrue(source.contains("lensProfile: outcome.lensProfile"),
                          "\(name): export must pass decodeDetailed's lensProfile to RenderInput")
            XCTAssertFalse(source.contains("decoder.decode(url"),
                           "\(name): export must not call decode(_:options:) and drop the outcome")
        }
    }

    // MARK: - 2. equivalence on a real RAW with a per-plane lens profile

    func testUIExportRendererMatchesLegacyPathByteForByte() throws {
        let url = try Self.fixtureURL()
        let profile = try XCTUnwrap(LensProfile.read(from: url),
                                    "fixture \(url.lastPathComponent) carries no DNG lens profile")
        XCTAssertTrue(profile.requiresOwnWarp,
                      "fixture must need its own warp for this test to be meaningful")

        let preset = ExportPreset(format: .jpeg, longEdge: 384, quality: 0.9, bitDepth: 8,
                                  colorSpace: .sRGB, sdrToneMapping: .none)
        let document = EditModel.neutral
        let item = ExportItem(id: "opt774", name: "opt774", edit: document, sourceURL: url)

        let newImage = try UIExportRenderer.render(item: item, preset: preset, native: nil)
        let oldImage = try legacyRender(item: item, preset: preset)

        // The decode outcome used by the renderer carries the same profile the old path read.
        let decoder = try RAWDecoder()
        let probe = try decoder.probe(url)
        let source = ImageSize(width: probe.nativeWidth, height: probe.nativeHeight)
        let content = document.geometry.outputPixels(in: source)
        let scale = preset.renderScale(content: content)
        let decodeScale = UIExportRenderer.decodeScaleLadder(scale)
        let inputs = document.decodeInputs
        let outcome = try decoder.decodeDetailed(url, options: DecodeOptions(
            decoderVersion: inputs.decoderVersion,
            decoderVersionPolicy: inputs.decoderVersionPolicy,
            decoderStoredVersion: inputs.decoderStoredVersion,
            decoderResolvedVersion: inputs.decoderResolvedVersion,
            decoderVersionPreference: DecoderVersionPreference.setting,
            scale: decodeScale,
            whiteBalance: inputs.whiteBalance,
            detail: inputs.detail))
        let outcomeProfile = try XCTUnwrap(outcome.lensProfile)
        XCTAssertEqual(outcomeProfile, profile)
        XCTAssertEqual(outcomeProfile.requiresOwnWarp,
                       LensProfile.read(from: url)?.requiresOwnWarp)

        XCTAssertEqual(newImage.size, oldImage.size, "lensProfile must not change output size")
        XCTAssertEqual(newImage.sha256(), oldImage.sha256(),
                       "reusing decodeDetailed's lensProfile must be byte-identical to the old re-read")
        print("Opt774 lens equivalence · profile=\(outcomeProfile.recipeComponent) "
              + "· warp=\(outcomeProfile.requiresOwnWarp) · \(newImage.size.width)×\(newImage.size.height)")
    }

    // MARK: - 3. reversed gate: a wrong profile changes the pixels

    func testWrongLensProfileChangesPixels() throws {
        let url = try Self.fixtureURL()
        let decoder = try RAWDecoder()
        let outcome = try decoder.decodeDetailed(url, options: DecodeOptions(scale: 0.25))
        let profile = try XCTUnwrap(outcome.lensProfile,
                                    "fixture must carry a lens profile")
        XCTAssertTrue(profile.requiresOwnWarp,
                      "fixture must need its own warp for this test to be meaningful")
        let first = try XCTUnwrap(profile.planes.first)
        let wrong = LensProfile(planes: Array(repeating: first, count: profile.planes.count),
                                centerX: profile.centerX, centerY: profile.centerY)
        XCTAssertFalse(wrong.requiresOwnWarp,
                       "the wrong profile collapses the three planes into Apple's single warp")

        let options = RenderOptions(canvas: nil, scale: 1,
                                    display: DisplayOptions(primaries: .sRGB, bitDepth: 8, headroom: 1),
                                    useCache: false, wantsPixels: true)
        let correctGraph = try RenderGraph(input: RenderInput(image: outcome.image,
                                                              identity: "opt774-wrong-profile",
                                                              lensProfile: profile),
                                           textureRetention: .none)
        defer { correctGraph.releaseAllTextures() }
        let wrongGraph = try RenderGraph(input: RenderInput(image: outcome.image,
                                                            identity: "opt774-wrong-profile",
                                                            lensProfile: wrong),
                                         textureRetention: .none)
        defer { wrongGraph.releaseAllTextures() }
        let correct = try XCTUnwrap(try correctGraph.render(.neutral, options: options).display)
        let wrongImage = try XCTUnwrap(try wrongGraph.render(.neutral, options: options).display)
        XCTAssertNotEqual(correct.sha256(), wrongImage.sha256(),
                          "a collapsed lens profile must move pixels, else the equivalence gate is blind")
    }

    // MARK: - helpers

    /// The pre-774 export pipeline: `decode` (drop outcome) + `RenderInput` without `lensProfile`,
    /// so `RenderInput.init` re-reads the profile from `sourceURL`.
    private func legacyRender(item: ExportItem, preset: ExportPreset) throws -> DisplayImage {
        let url = try XCTUnwrap(item.sourceURL)
        let edit = item.edit ?? .neutral
        let decoder = try RAWDecoder()
        let probe = try decoder.probe(url)
        let source = ImageSize(width: probe.nativeWidth, height: probe.nativeHeight)
        let content = edit.geometry.outputPixels(in: source)
        let scale = preset.renderScale(content: content)
        let decodeScale = UIExportRenderer.decodeScaleLadder(scale)
        let inputs = edit.decodeInputs
        let exportWhiteBalance = inputs.whiteBalance
        let decoded = try decoder.decode(url, options: DecodeOptions(
            decoderVersion: inputs.decoderVersion,
            decoderVersionPolicy: inputs.decoderVersionPolicy,
            decoderStoredVersion: inputs.decoderStoredVersion,
            decoderResolvedVersion: inputs.decoderResolvedVersion,
            decoderVersionPreference: DecoderVersionPreference.setting,
            scale: decodeScale,
            whiteBalance: exportWhiteBalance,
            detail: inputs.detail))
        let identity = "export|\(item.id)|v\(decoded.decoderVersion)"
            + String(format: "|s%.4f", decodeScale)
        let graph = try RenderGraph(input: RenderInput(image: decoded, identity: identity,
                                                      sourceURL: url,
                                                      whiteBalance: exportWhiteBalance),
                                    textureRetention: .none)
        defer { graph.releaseAllTextures() }
        let options = RenderOptions(canvas: nil,
                                    scale: scale / Double(decodeScale),
                                    display: DisplayOptions(primaries: preset.colorSpace,
                                                            bitDepth: preset.effectiveBitDepth,
                                                            headroom: 1),
                                    useCache: false,
                                    wantsPixels: true)
        let result = try graph.render(edit, options: options)
        return try XCTUnwrap(result.display)
    }

    private static func fixtureURL() throws -> URL {
        let candidates = [
            ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"],
            NSString(string: "~/Desktop/test/L1030433.dng").expandingTildeInPath,
        ].compactMap { $0 }
        for c in candidates where FileManager.default.isReadableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        throw XCTSkip("no RAW fixture; set PHOTONS_TEST_RAW")
    }

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // PhotonsUITests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // package root
    }

    private static var exportSheetSource: URL {
        repoRoot.appendingPathComponent("Sources/PhotonsUI/ExportSheet.swift")
    }

    private static var cliExportSource: URL {
        repoRoot.appendingPathComponent("Sources/photonsctl/export.swift")
    }
}
