import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import PhotonsCore
@testable import PhotonsExport

/// 777 — `.none` skips `SourceMetadata.read` in `BatchExporter`, and the output must stay
/// byte-for-byte identical to the old path (read the source, then let `.none` discard it).
final class Opt777MetadataSkipTests: XCTestCase {

    private var scratch: URL!
    private var source: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-opt777-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        source = try makeSourceJPEG()
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - fixtures

    private func makeSourceJPEG() throws -> URL {
        let url = scratch.appendingPathComponent("src.jpg")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))

        let xmp = CGImageMetadataCreateMutable()
        var err: Unmanaged<CFError>?
        for (uri, prefix) in [
            ("http://purl.org/dc/elements/1.1/", "dc"),
            ("http://ns.adobe.com/exif/1.0/", "exif"),
        ] {
            _ = CGImageMetadataRegisterNamespaceForPrefix(xmp, uri as CFString,
                                                          prefix as CFString, &err)
        }
        XCTAssertTrue(CGImageMetadataSetValueWithPath(
            xmp, nil, "dc:subject" as CFString, ["street", "night"] as CFArray))
        XCTAssertTrue(CGImageMetadataSetValueWithPath(
            xmp, nil, "exif:GPSLatitude" as CFString, "31,13.824N" as CFString))
        XCTAssertTrue(CGImageMetadataSetValueWithPath(
            xmp, nil, "exif:GPSLongitude" as CFString, "121,28.422E" as CFString))

        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "XF 23mm F1.4 R",
                kCGImagePropertyExifDateTimeOriginal: "2026:10:31 21:00:00",
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "FUJIFILM",
                kCGImagePropertyTIFFModel: "X-T5",
                kCGImagePropertyTIFFArtist: "Ada Lovelace",
                kCGImagePropertyTIFFCopyright: "© 2026 Ada",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 31.2304,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.4737,
                kCGImagePropertyGPSLongitudeRef: "E",
            ],
        ]
        CGImageDestinationAddImageAndMetadata(dest, try sourceCGImage(), xmp,
                                              properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func sourceCGImage() throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 24,
                                              bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        return try XCTUnwrap(context.makeImage())
    }

    private func image() -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: 32 * 24 * 4)
        for y in 0..<24 {
            for x in 0..<32 {
                let o = (y * 32 + x) * 4
                let t = Float(x) / 31
                rgba[o] = Float16(0.1 + 0.7 * t)
                rgba[o + 1] = Float16(0.2 + 0.5 * t)
                rgba[o + 2] = Float16(0.3 + 0.3 * t)
                rgba[o + 3] = 1
            }
        }
        return DisplayImage(width: 32, height: 24, rgba: rgba,
                            primaries: .displayP3, bitDepth: 8)
    }

    private func item() -> ExportItem {
        var edit = EditModel.neutral
        edit.light.exposure = 0.75
        return ExportItem(id: "1", name: "src", edit: edit, sourceURL: source,
                          author: "Ada Lovelace", copyright: "© 2026 Ada")
    }

    /// The pre-777 path: read source metadata unconditionally, strip location, then hand the
    /// context to `Exporter.write`. `.none` discards everything, which is what makes byte equality
    /// the acceptance gate for skipping the read.
    private func writeOldPath(_ preset: ExportPreset, to url: URL) throws {
        let item = item()
        var sourceMetadata = SourceMetadata.read(from: item.sourceURL)
        if preset.removeLocation, var stripped = sourceMetadata {
            stripped.gps = [:]
            if let xmp = stripped.xmp {
                stripped.xmp = XMPWriter.metadataWithoutLocation(xmp) ?? xmp
            }
            sourceMetadata = stripped
        }
        let pngAt16 = preset.format == .png && preset.effectiveBitDepth == 16
        let embedsXMP = preset.metadataLevel == .all && preset.writeXMP
            && item.edit != nil && preset.format.supportsXMPEmbedding && !pngAt16
        let metadata = ExportMetadataContext(level: preset.metadataLevel,
                                             source: sourceMetadata,
                                             edit: item.edit,
                                             author: item.author,
                                             copyright: item.copyright,
                                             embedXMP: embedsXMP,
                                             ppi: preset.effectivePPI)
        try Exporter.write(image(), to: url, options: preset.exportOptions, metadata: metadata)
    }

    // MARK: - tests

    func testNoneMatchesOldReadPathByteForByte() throws {
        for format in [ExportFormat.jpeg, .png, .tiff] {
            for removeLocation in [false, true] {
                for ppi in [nil, 300] as [Int?] {
                    let tag = "\(format.rawValue)-loc\(removeLocation ? 1 : 0)-ppi\(ppi.map(String.init) ?? "nil")"
                    let preset = ExportPreset(format: format, writeXMP: true, ppi: ppi,
                                              metadataLevel: .none,
                                              removeLocation: removeLocation)

                    let outDir = scratch.appendingPathComponent("new-\(tag)", isDirectory: true)
                    let report = BatchExporter.run(items: [item()],
                                                   preset: preset,
                                                   outputDirectory: outDir,
                                                   render: { _, _ in self.image() })
                    let outcome = try XCTUnwrap(report.written.first, tag)
                    let newURL = try XCTUnwrap(outcome.fileURL, tag)

                    let oldDir = scratch.appendingPathComponent("old-\(tag)", isDirectory: true)
                    try FileManager.default.createDirectory(at: oldDir,
                                                            withIntermediateDirectories: true)
                    let oldURL = oldDir.appendingPathComponent(
                        "src.\(format.fileExtension)")
                    try writeOldPath(preset, to: oldURL)

                    let newData = try Data(contentsOf: newURL)
                    let oldData = try Data(contentsOf: oldURL)
                    XCTAssertEqual(newData, oldData,
                                   "\(tag): .none export must stay byte-identical after skipping read")
                    XCTAssertFalse(newData.isEmpty, tag)
                }
            }
        }
    }
}
