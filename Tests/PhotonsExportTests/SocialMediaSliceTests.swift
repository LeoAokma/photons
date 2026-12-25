import XCTest
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import PhotonsCore
@testable import PhotonsExport

final class SocialMediaSliceTests: XCTestCase {
    func testMatchesOriginalPythonGeometryFixtures() throws {
        // Values produced by the original slicer.py, not recomputed by the Swift implementation.
        let fixtures: [(Int, Int, Double, Int, Int, Int, Int, Int)] = [
            (18344,11638,68.6,3,6174,3917,1413,41), (21210,8706,79.5,4,9540,3916,1230,42),
            (21189,20335,68,2,4080,3916,960,42), (18279,21463,90,2,3066,3600,1467,200),
            (3000,4000,90,1,2700,3600,150,200), (6000,4000,90,2,5400,3600,300,200),
            (100,30000,90,1,12,3600,1494,200), (5001,4000,81.6,2,4896,3916,552,42)
        ]
        for (w,h,fill,count,pw,ph,x,y) in fixtures {
            var settings = SliceSettings()
            let size = ImageSize(width: w, height: h)
            settings.fill = min(90, try SliceLayout.maximumFill(size: size, settings: settings))
            XCTAssertEqual(settings.fill, fill)
            let layout = try SliceLayout.plan(size: size, settings: settings)
            XCTAssertEqual(layout.count, count)
            XCTAssertEqual(layout.photoWidth, pw); XCTAssertEqual(layout.photoHeight, ph)
            XCTAssertEqual(layout.x, x); XCTAssertEqual(layout.y, y)
        }
        for edge in SliceSettings.resolutions {
            for landscape in [false, true] {
                var settings = SliceSettings()
                settings.width = landscape ? edge : edge * 3 / 4
                settings.height = landscape ? edge * 3 / 4 : edge
                let size = ImageSize(width: 21210, height: 8706)
                settings.fill = min(90, try SliceLayout.maximumFill(size: size, settings: settings))
                let before = try SliceLayout.plan(size: size, settings: settings)
                settings.fill = 10
                let after = try SliceLayout.plan(size: size, settings: settings)
                XCTAssertEqual(before.count, after.count)
                XCTAssertGreaterThan(before.x, 0); XCTAssertGreaterThan(before.y, 0)
                XCTAssertLessThanOrEqual(abs(before.x * 2 + before.photoWidth - before.canvasWidth), 1)
                XCTAssertLessThanOrEqual(abs(before.y * 2 + before.photoHeight - before.tileHeight), 1)
            }
        }
    }

    func testInvalidAndExcessiveGeometryIsRejected() throws {
        var settings = SliceSettings()
        // ImageSize itself normalizes zero to one; oversized sources still fail before allocation.
        XCTAssertThrowsError(try SliceLayout.plan(size: .init(width: 800_000_001, height: 1), settings: settings))
        XCTAssertThrowsError(try SliceLayout.plan(size: .init(width: 100_000, height: 100), settings: settings))
        settings.width = 1900
        XCTAssertThrowsError(try settings.validate())
        settings = SliceSettings(); settings.fill = .nan
        XCTAssertThrowsError(try settings.validate())
        settings.fill = 98
        XCTAssertThrowsError(try SliceLayout.plan(size: .init(width: 1000, height: 1000), settings: settings))
    }

    private func frame(width: Int = 240, height: Int = 120, primaries: OutputPrimaries = .sRGB) -> DisplayImage {
        var pixels = [Float16](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                // A hotspot confined to the first tile; the last tile has no HDR pixels.
                // The central gray band and the white border must match across every slice.
                let v: Float16 = x < width / 4 && y < height / 4 ? 4 : 0.4
                let o = (y * width + x) * 4
                pixels[o] = v; pixels[o+1] = v; pixels[o+2] = v
            }
        }
        return LinearPixels(width: width, height: height, rgba: pixels, primaries: primaries)
            .displaySDR(bitDepth: 8, toneMap: .global)
    }

    func testReassembledTilesMatchWholeFrameInBothCompanions() throws {
        let layout = SliceLayout(count: 4, tileWidth: 60, tileHeight: 80,
                                 photoWidth: 213, photoHeight: 62, x: 13, y: 9)
        var settings = SliceSettings(); settings.resampling = .nearest
        let group = try PreparedSlices(photo: frame(width: 213, height: 62), layout: layout, settings: settings)
        for index in 0..<4 {
            let tile = try group.tile(at: index)
            for y in 0..<80 {
                for x in 0..<60 {
                    let globalX = index * 60 + x, o = (y * 60 + x) * 4
                    let inside = globalX >= 13 && globalX < 226 && y >= 9 && y < 71
                    for c in 0..<4 {
                        let source = inside ? ((y - 9) * 213 + globalX - 13) * 4 + c : 0
                        XCTAssertEqual(tile.rgba[o+c], inside ? group.photo.rgba[source] : 1)
                        XCTAssertEqual(tile.linear!.rgba[o+c], inside ? group.photo.linear!.rgba[source] : 1)
                    }
                }
            }
        }
        XCTAssertThrowsError(try group.tile(at: 4))
    }

    func testEveryResamplerPreservesHDRAndDimensions() throws {
        for method in SliceResampling.allCases {
            let image = try SlicePixels.resize(frame(), width: 121, height: 61, method: method)
            XCTAssertEqual(image.width, 121); XCTAssertEqual(image.height, 61)
            XCTAssertGreaterThan(GainMapHEIC.peak(of: try XCTUnwrap(image.linear)), 3)
            XCTAssertTrue(image.rgba.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        }
    }

    func testSharpeningPrecedesTheSharedSDRProjection() throws {
        var settings = SliceSettings(); settings.resampling = .lanczosSharp
        let layout = SliceLayout(count: 3, tileWidth: 64, tileHeight: 96,
                                 photoWidth: 176, photoHeight: 88, x: 8, y: 4)
        let group = try PreparedSlices(photo: frame(), layout: layout, settings: settings)
        let linear = try XCTUnwrap(group.photo.linear)
        let expectedBase = linear.displaySDR(bitDepth: 8, toneMap: .global)
        XCTAssertEqual(group.photo.rgba, expectedBase.rgba)
        XCTAssertLessThan(group.headroom, 16, "Sharpening must not manufacture a near-zero SDR denominator")
    }

    func testLegacyManifestAndLowQualityPresetRoundTrip() throws {
        let json = """
        {"width":1800,"height":2400,"fill":75,"resampling":"bilinear","quality":82,"dynamicRange":"sdr"}
        """
        var settings = try JSONDecoder().decode(SliceSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.exportPreset.format, .jpeg)
        XCTAssertEqual(settings.exportPreset.quality, 0.82)
        XCTAssertFalse(settings.exportPreset.isHDR)
        settings.exportPreset = ExportPreset(format: .heic, quality: 0.19, bitDepth: 10,
            colorSpace: .displayP3, hdr: HDRExport(halfSize: true))
        try settings.validate()
        XCTAssertEqual(settings.quality, 19)
        XCTAssertEqual(settings.dynamicRange, .hdr)
        XCTAssertEqual(try JSONDecoder().decode(SliceSettings.self, from: JSONEncoder().encode(settings)), settings)
    }

    @available(macOS 14.1, *)
    func testAppleHEICPreservesRequestedDepthInPhotosAndEverySlice() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("pano.dng")
        let layout = SliceLayout(count: 2, tileWidth: 128, tileHeight: 96, photoWidth: 160, photoHeight: 80, x: 48, y: 8)
        let image = frame(width: 160, height: 80, primaries: .displayP3)
        for depth in [8, 10] {
            var settings = SliceSettings()
            settings.exportPreset = ExportPreset(format: .heic, quality: 0.85, bitDepth: depth,
                colorSpace: .displayP3, hdr: HDRExport(gainMap: .apple, halfSize: true), metadataLevel: .none)
            let group = try PreparedSlices(photo: image, layout: layout, settings: settings)
            let files = try SocialMediaSliceExporter.write(group: group, source: source, settings: settings,
                to: directory.appendingPathComponent("tiles-\(depth)"))
            let photo = directory.appendingPathComponent("photo-\(depth).heic")
            try Exporter.write(image, to: photo, options: settings.exportPreset.exportOptions)
            XCTAssertEqual(files.count, 2)
            for file in [photo] + files {
                let io = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
                let info = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(io, 0, nil) as? [CFString: Any])
                XCTAssertEqual(info[kCGImagePropertyDepth] as? Int, depth, file.lastPathComponent)
                XCTAssertEqual(try XCTUnwrap(CGImageSourceCreateImageAtIndex(io, 0, nil)).bitsPerComponent, depth)
                XCTAssertEqual(info[kCGImagePropertyProfileName] as? String, "Display P3")
                let aux = try XCTUnwrap(CGImageSourceCopyAuxiliaryDataInfoAtIndex(io, 0,
                    kCGImageAuxiliaryDataTypeHDRGainMap) as? [CFString: Any])
                let description = try XCTUnwrap(aux[kCGImageAuxiliaryDataInfoDataDescription] as? [String: Any])
                XCTAssertEqual(description["Width"] as? Int, (file == photo ? image.width : layout.tileWidth) / 2)
                let expected = file == photo ? 4 : group.headroom
                XCTAssertEqual(try XCTUnwrap(GainMapHEIC.readHeadroom(at: file)), expected, accuracy: 0.01)
            }
        }
    }

    func testEveryAvailableContainerAndHDRKindWritesActualTiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("photons-slices-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("pano.dng")
        let destination = SocialMediaSliceExporter.outputDirectory(source: source)
        let layout = SliceLayout(count: 2, tileWidth: 128, tileHeight: 96, photoWidth: 160, photoHeight: 80, x: 48, y: 8)
        let image = frame(width: 160, height: 80)
        var previous: [URL] = []
        for format in ExportFormat.availableHere {
            for kind in format.hdrKinds {
                if #unavailable(macOS 15), format == .avif && kind == .gainMap { continue }
                var settings = SliceSettings()
                settings.exportPreset = ExportPreset(format: format, quality: 0.42, bitDepth: format.bitDepths.last!,
                    colorSpace: .sRGB, sdrToneMapping: .standard, hdr: HDRExport(kind: kind, halfSize: true),
                    metadataLevel: .none)
                let group = try PreparedSlices(photo: image, layout: layout, settings: settings)
                let files = try SocialMediaSliceExporter.write(group: group, source: source, settings: settings,
                                                                to: destination, replace: true)
                let manifest = try JSONDecoder().decode(SliceManifest.self, from: Data(contentsOf: destination.appendingPathComponent("slices.json")))
                XCTAssertEqual(manifest.files, files.map(\.lastPathComponent))
                XCTAssertEqual(manifest.settings.exportPreset, settings.exportPreset)
                XCTAssertEqual(manifest.hdr != nil, kind != .none)
                XCTAssertEqual(manifest.hdr?.gainMap != nil, kind == .gainMap)
                XCTAssertEqual(files.count, 2)
                for file in previous where file.pathExtension != format.fileExtension {
                    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                }
                previous = files
                for (index, file) in files.enumerated() {
                    XCTAssertEqual(file.lastPathComponent, "pano_slice_00\(index + 1).\(format.fileExtension)")
                    let src = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
                    XCTAssertEqual(CGImageSourceGetType(src) as String?, format.utType.identifier)
                    let info = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
                    XCTAssertEqual(info[kCGImagePropertyPixelWidth] as? Int, 128)
                    XCTAssertEqual(info[kCGImagePropertyPixelHeight] as? Int, 96)
                    XCTAssertEqual(info[kCGImagePropertyDepth] as? Int, settings.exportPreset.effectiveBitDepth, "\(format) \(kind)")
                    if format.supports16Bit, kind == .pq || kind == .hlg {
                        let profile = try XCTUnwrap(info[kCGImagePropertyProfileName] as? String)
                        XCTAssertTrue(profile.contains(kind.rawValue.uppercased()), profile)
                    }
                    if kind == .gainMap, #available(macOS 15, *) {
                        XCTAssertNotNil(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap))
                        XCTAssertEqual(try XCTUnwrap(GainMapHEIC.readHeadroom(at: file)), group.headroom, accuracy: 0.01)
                    }
                }
            }
        }
    }

    func testSliceMetadataAndManagedSidecarsFollowThePreset() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("photons-slices-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("pano.dng")
        let item = ExportItem(id: "a", name: "pano", edit: .neutral, sourceURL: source)
        let destination = SocialMediaSliceExporter.outputDirectory(source: source)
        let layout = SliceLayout(count: 1, tileWidth: 240, tileHeight: 180, photoWidth: 240, photoHeight: 120, x: 0, y: 30)
        var settings = SliceSettings()
        settings.exportPreset = ExportPreset(format: .png, bitDepth: 16, colorSpace: .sRGB,
            sdrToneMapping: .standard, writeXMP: true, ppi: 300)
        let group = try PreparedSlices(photo: frame(), layout: layout, settings: settings)
        XCTAssertNil(group.photo.linear)
        let expected = try XCTUnwrap(frame().linear).displaySDR(bitDepth: 16, toneMap: .standard)
        let middle = (60 * 240 + 120) * 4
        XCTAssertEqual(Float(group.photo.rgba[middle]), Float(expected.rgba[middle]), accuracy: 0.005)
        let files = try SocialMediaSliceExporter.write(group: group, item: item, to: destination)
        let sidecar = files[0].deletingPathExtension().appendingPathExtension("xmp")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecar.path))
        let note = destination.appendingPathComponent("pano_slice_notes.png")
        try Data("keep".utf8).write(to: note)
        let info = try XCTUnwrap(CGImageSourceCreateWithURL(files[0] as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(info, 0, nil) as? [CFString: Any])
        XCTAssertEqual(try XCTUnwrap(properties[kCGImagePropertyDPIWidth] as? Double), 300, accuracy: 1)
        settings.exportPreset = ExportPreset(format: .tiff, bitDepth: 16, colorSpace: .sRGB,
            hdrKind: .pq, watermarkText: "Test")
        let second = try PreparedSlices(photo: frame(), layout: layout, settings: settings)
        let photo = frame()
        let marked = Watermark.apply(to: photo, preset: settings.exportPreset)
        let linear = try XCTUnwrap(marked.linear)
        XCTAssertNotEqual(linear.rgba, photo.linear?.rgba)
        XCTAssertEqual(GainMapHEIC.peak(of: linear), 4)
        let output = try SocialMediaSliceExporter.write(group: second, item: item, to: destination, replace: true)
        XCTAssertEqual(output.first?.pathExtension, "tif")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertEqual(try Data(contentsOf: note), Data("keep".utf8))
        try Data("external".utf8).write(to: sidecar)
        XCTAssertThrowsError(try SocialMediaSliceExporter.write(group: group, item: item, to: destination, replace: true))
        XCTAssertEqual(try Data(contentsOf: sidecar), Data("external".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: output[0].path))
    }

    func testHDRFilesShareMetadataWhiteAndSeamLuminanceIncludingDarkTile() throws {
        guard #available(macOS 15, *) else { throw XCTSkip("ISO gain map requires macOS 15") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("photons-slices-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("pano.jpg")
        var settings = SliceSettings()
        settings.width = 1800; settings.height = 2400; settings.fill = 75; settings.quality = 100
        settings.resampling = .bilinear
        let layout = try SliceLayout.plan(size: .init(width: 240, height: 120), settings: settings)
        let group = try PreparedSlices(photo: frame(), layout: layout, settings: settings)
        let destination = SocialMediaSliceExporter.outputDirectory(source: source)
        let files = try SocialMediaSliceExporter.write(group: group, source: source, settings: settings, to: destination)
        XCTAssertEqual(files.count, 3)
        var metadata: [String] = [], whites: [Float] = [], grays: [Float] = [], seams: [(Float, Float)] = []
        for file in files {
            let src = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
            let info = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any])
            XCTAssertEqual(info[kCGImagePropertyPixelWidth as String] as? Int, 1800)
            XCTAssertEqual(info[kCGImagePropertyPixelHeight as String] as? Int, 2400)
            let aux = try XCTUnwrap(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap) as? [String: Any])
            let raw = try XCTUnwrap(aux[kCGImageAuxiliaryDataInfoMetadata as String])
            let packet = try XCTUnwrap(CGImageMetadataCreateXMPData(raw as! CGImageMetadata, nil))
            metadata.append(try XCTUnwrap(String(data: packet as Data, encoding: .utf8)))
            XCTAssertEqual(try XCTUnwrap(GainMapHEIC.readHeadroom(at: file)), group.headroom, accuracy: 0.01)
            let ci = try XCTUnwrap(CIImage(contentsOf: file, options: [.expandToHDR: true]))
            whites.append(sample(ci, x: 900, y: 20))
            grays.append(sample(ci, x: 900, y: 1200))
            seams.append((sample(ci, x: 0, y: 1200), sample(ci, x: 1799, y: 1200)))
        }
        XCTAssertEqual(Set(metadata).count, 1, "Every HDR parameter must be identical, even on the dark last tile")
        for white in whites { XCTAssertEqual(white, 1, accuracy: 0.025) }
        for gray in grays { XCTAssertEqual(gray, grays[0], accuracy: 0.015) }
        for i in 0..<(seams.count - 1) { XCTAssertEqual(seams[i].1, seams[i+1].0, accuracy: 0.015) }
        let manifest = try JSONDecoder().decode(SliceManifest.self, from: Data(contentsOf: destination.appendingPathComponent("slices.json")))
        XCTAssertEqual(manifest.hdr?.headroom, group.headroom)
        XCTAssertEqual(manifest.hdr?.referenceWhite, 1)
        XCTAssertEqual(manifest.hdr?.halfSize, false)
    }

    private func sample(_ image: CIImage, x: Int, y: Int) -> Float {
        var pixel = [Float](repeating: 0, count: 4)
        CIContext().render(image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
        return pixel[0]
    }

    func testSDRReplacementPreservesOtherFilesAndCancellationKeepsPreviousGroup() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("photons-slices-\(UUID())")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let source = directory.appendingPathComponent("pano.jpg")
        let sourceData = Data("source remains untouched".utf8)
        try sourceData.write(to: source)
        var settings = SliceSettings()
        settings.dynamicRange = .sdr; settings.width = 1800; settings.height = 2400; settings.fill = 75; settings.resampling = .bilinear
        let destination = SocialMediaSliceExporter.outputDirectory(source: source)
        func group(_ settings: SliceSettings) throws -> PreparedSlices {
            try PreparedSlices(photo: frame(), layout: SliceLayout.plan(size: .init(width: 240, height: 120), settings: settings), settings: settings)
        }
        let first = try group(settings)
        let files = try SocialMediaSliceExporter.write(group: first, source: source, settings: settings, to: destination)
        let io = try XCTUnwrap(CGImageSourceCreateWithURL(files[0] as CFURL, nil))
        if #available(macOS 15, *) {
            XCTAssertNil(CGImageSourceCopyAuxiliaryDataInfoAtIndex(io, 0, kCGImageAuxiliaryDataTypeISOGainMap))
        }
        let keep = destination.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: keep)
        // A previous Python manifest with a path-traversal entry cannot delete outside the group.
        try JSONSerialization.data(withJSONObject: ["files": files.map(\.lastPathComponent) + ["../pano.jpg"]])
            .write(to: destination.appendingPathComponent("slices.json"))
        settings.width = 2400; settings.height = 1800; settings.fill = 70
        let second = try group(settings)
        _ = try SocialMediaSliceExporter.write(group: second, source: source, settings: settings, to: destination, replace: true)
        XCTAssertFalse(fm.fileExists(atPath: files[2].path))
        XCTAssertEqual(try Data(contentsOf: keep), Data("keep".utf8))
        let before = try snapshot(destination)
        XCTAssertThrowsError(try SocialMediaSliceExporter.write(group: second, source: source, settings: settings, to: destination))
        let token = CancellationToken()
        XCTAssertThrowsError(try SocialMediaSliceExporter.write(group: second, source: source, settings: settings,
            to: destination, replace: true, cancellation: token, progress: { _, _ in token.cancel() })) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(try snapshot(destination), before)
        XCTAssertEqual(try Data(contentsOf: source), sourceData)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix(".pano_slicer_") })
    }

    private func snapshot(_ directory: URL) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }
}
