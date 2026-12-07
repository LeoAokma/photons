#if os(macOS)
import AppKit
import CoreImage
import ImageIO
import XCTest
import PhotonsCatalog
@testable import PhotonsCore
import PhotonsExport
@testable import PhotonsUI

@MainActor
final class IQ4LibraryTests: XCTestCase {
    func testImportBrowseEditExportAndSwitchLibraries() async throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_IIQ"] else {
            throw XCTSkip("Set PHOTONS_TEST_IIQ to P0007775.IIQ")
        }
        _ = NSApplication.shared
        let fm = FileManager.default
        let original = URL(fileURLWithPath: path)
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let library = work.appendingPathComponent("A.photonslibrary")
        let next = work.appendingPathComponent("B.photonslibrary")
        _ = try Catalog.create(at: library)
        _ = try Catalog.create(at: next)
        let session = CatalogSession(remembersRecentLibrary: false)
        try session.open(library)
        let importer = ImportCoordinator(session: session)
        let summary: ImportSummary = await withCheckedContinuation { continuation in
            importer.start(ImportRequest(sources: [original], includeSubfolders: false)) {
                continuation.resume(returning: $0)
            }
        }
        XCTAssertNil(importer.lastError)
        XCTAssertEqual(summary.added, 1)
        let asset = try XCTUnwrap(session.anchorAsset)
        XCTAssertEqual(asset.width, 14204)
        XCTAssertEqual(asset.height, 10652)
        let source = try XCTUnwrap(session.fileURL(for: asset))
        XCTAssertEqual(source.standardizedFileURL, original.standardizedFileURL)
        let cache = IIQImageCache.shared
        func dngs() -> [URL] {
            (fm.enumerator(at: cache.root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
                .filter { $0.pathExtension == "dng" }
        }
        let browser = ThumbnailProvider.shared(for: try XCTUnwrap(session.thumbnailCache))
        let key = ThumbnailProvider.browserKey(for: asset, document: session.edit)
        XCTAssertEqual(key, .preview(contentHash: asset.contentHash, tier: .t512))
        let preview = try browser.produce(key, source: source)
        XCTAssertFalse(preview.data.isEmpty)
        XCTAssertTrue(dngs().isEmpty, "import and neutral browser must not unpack")
        let decoder = try RAWDecoder()
        let decoded = try decoder.decode(source, options: DecodeOptions(scale: 0.125))
        let graph = try RenderGraph(input: RenderInput(image: decoded, identity: asset.id, sourceURL: source))
        let before = try XCTUnwrap(graph.render(session.edit).display).sha256()
        session.applyEdit { $0.light.exposure = 1 }
        XCTAssertTrue(session.commitEdit(label: "IQ4 +1 EV"))
        let after = try XCTUnwrap(graph.render(session.edit).display).sha256()
        XCTAssertNotEqual(before, after)
        XCTAssertTrue(ThumbnailProvider.browserKey(for: asset, document: session.edit).spec.isHDFamily)
        let dng = try XCTUnwrap(dngs().first)
        let created = try fm.attributesOfItem(atPath: dng.path)[.creationDate] as? Date
        let preset = ExportPreset(format: .jpeg, longEdge: 2048, quality: 0.9, bitDepth: 8, colorSpace: .sRGB)
        let report = BatchExporter.run(items: session.exportItems(for: [asset]), preset: preset,
                                       outputDirectory: work, concurrency: 1) { item, preset in
            try UIExportRenderer.render(item: item, preset: preset, native: nil)
        }
        let output = try XCTUnwrap(report.written.first?.fileURL, "\(report.failures)")
        XCTAssertEqual(try ImageSourceDecoder.size(at: output), ImageSize(width: 2048, height: 1536))
        XCTAssertEqual(dngs(), [dng])
        try session.open(library)
        XCTAssertThrowsError(try session.open(work.appendingPathComponent("absent.photonslibrary")))
        XCTAssertEqual(try fm.attributesOfItem(atPath: dng.path)[.creationDate] as? Date, created)
        let live = try XCTUnwrap(RAWDecoder.developmentFilter(for: source))
        try session.open(next)
        XCTAssertTrue(dngs().isEmpty)
        live.scaleFactor = 0.125
        let image = try XCTUnwrap(live.outputImage)
        XCTAssertNotNil(CIContext().createCGImage(image, from: image.extent))
        try session.open(library)
        XCTAssertTrue(dngs().isEmpty)
        print("IQ4: original \(asset.width ?? 0)x\(asset.height ?? 0); preview \(preview.source); edited \(before.prefix(12)) -> \(after.prefix(12)); JPEG \(report.bytes) bytes")
    }
}
#endif
