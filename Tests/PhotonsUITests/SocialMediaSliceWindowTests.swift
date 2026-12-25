import XCTest
import AppKit
import ImageIO
import UniformTypeIdentifiers
import PhotonsCore
import PhotonsExport
@testable import PhotonsUI

@MainActor
final class SocialMediaSliceWindowTests: XCTestCase {
    func testMenuRequiresASelection() {
        _ = NSApplication.shared
        let editor = EditorWindowController()
        if let window = editor.window { TestWindows.adopt(window) }
        let item = NSMenuItem(title: "社交媒体切片输出", action: #selector(EditorWindowController.socialMediaSlicesAction(_:)), keyEquivalent: "")
        XCTAssertFalse(editor.validateMenuItem(item))
    }

    func testRasterOrientationAndEditsUseTheExportGraph() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("photons-slice-ui-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("rotated.jpg")
        let image = fixture(width: 240, height: 120)
        let upright = directory.appendingPathComponent("upright.jpg")
        try Exporter.write(image, to: upright, options: .init(quality: 1))
        let uprightFrame = try UIExportRenderer.render(item: .init(id: "upright", name: "upright", edit: .neutral, sourceURL: upright),
            preset: ExportPreset(format: .jpeg, longEdge: 240, colorSpace: .sRGB, hdr: HDRExport()), native: nil)
        let top = (20 * uprightFrame.width + 20) * 4
        let bottom = ((uprightFrame.height - 20) * uprightFrame.width + 20) * 4
        XCTAssertGreaterThan(uprightFrame.rgba[top], uprightFrame.rgba[top+2], "The sky/top of a raster must stay at the top")
        XCTAssertGreaterThan(uprightFrame.rgba[bottom+2], uprightFrame.rgba[bottom])
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try Exporter.cgImage(image, bitDepth: 8),
                                  [kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertFalse(UIExportSource.isRAW(url))
        XCTAssertEqual(try UIExportSource.size(at: url), ImageSize(width: 120, height: 240))
        let decoded = try UIExportSource.decodeRaster(url, scale: 1)
        // Clockwise orientation turns the original blue bottom into the left side.
        let left = (120 * 120 + 20) * 4, right = (120 * 120 + 100) * 4
        XCTAssertGreaterThan(decoded.rgba[left+2], decoded.rgba[left])
        XCTAssertGreaterThan(decoded.rgba[right], decoded.rgba[right+2])
        let preset = ExportPreset(format: .jpeg, longEdge: 100, colorSpace: .sRGB, hdr: HDRExport())
        let neutral = try UIExportRenderer.render(item: .init(id: "raster", name: "rotated", edit: .neutral, sourceURL: url),
                                                 preset: preset, native: nil)
        var edit = EditModel.neutral
        edit.geometry.crop = NormalizedRect(x: 0, y: 0, width: 1, height: 0.5)
        let cropped = try UIExportRenderer.render(item: .init(id: "crop", name: "rotated", edit: edit, sourceURL: url),
                                                 preset: preset, native: nil)
        XCTAssertEqual(neutral.width, 50); XCTAssertEqual(neutral.height, 100)
        XCTAssertEqual(cropped.width, cropped.height)
        XCTAssertNotNil(neutral.linear)
    }

    func testHDRRasterInputRetainsHighlights() throws {
        guard #available(macOS 15, *) else { throw XCTSkip("ISO gain maps require macOS 15") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("photons-slice-hdr-\(UUID()).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        var pixels = [Float16](repeating: 4, count: 120 * 80 * 4)
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 1 }
        let linear = LinearPixels(width: 120, height: 80, rgba: pixels, primaries: .sRGB)
        let sdr = linear.displaySDR(bitDepth: 8, toneMap: .global)
        try GainMapHEIC.write(sdr: sdr, linear: linear, to: url,
                             options: .init(halfSize: false, quality: 1), format: .jpeg)
        let decoded = try UIExportSource.decodeRaster(url, scale: 1)
        XCTAssertGreaterThan(Float(decoded.rgba[0]), 2)
        let rendered = try UIExportRenderer.render(item: .init(id: "hdr", name: "hdr", edit: .neutral, sourceURL: url),
            preset: ExportPreset(format: .jpeg, longEdge: 120, colorSpace: .sRGB, hdr: HDRExport()), native: nil)
        XCTAssertGreaterThan(GainMapHEIC.peak(of: try XCTUnwrap(rendered.linear)), 2)
    }

    func testSliceAndPhotoPresetsOfferTheSameHEICDepths() throws {
        let store = ExportSheetFooterTests.MemoryDraftStore()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let presets = ExportPresetStore(directory: root)
        let photo = ExportSheetModel(presetStore: presets, draftStore: store)
        let initial = SocialMediaSliceModel(items: [], photoDrafts: store, hdrPreview: true).settings.exportPreset
        XCTAssertEqual(initial.format, photo.preset.format)
        XCTAssertEqual(initial.bitDepth, photo.preset.bitDepth)
        let slices = ExportSheetModel(preset: initial, presetStore: presets, draftStore: store)
        slices.configureSlices(sources: [root.appendingPathComponent("photo.dng")],
                               tileSize: .init(width: 3000, height: 4000), count: 3)
        for depth in [8, 10] {
            photo.selectFormat(.heic)
            photo.setHDRKind(.gainMap)
            photo.selectBitDepth(depth)
            let name = "HEIC-\(depth)"
            XCTAssertTrue(photo.savePreset(named: name))
            slices.selectFormat(.jpeg)
            XCTAssertEqual(slices.bitDepths, [8])
            slices.loadPreset(named: name)
            XCTAssertNil(slices.presetError)
            XCTAssertEqual(slices.bitDepths, [8, 10])
            XCTAssertEqual(slices.effectivePreset.exportOptions.bitDepth, depth)
            for kind in [HDRKind.pq, .hlg, .gainMap] {
                for sheet in [photo, slices] {
                    sheet.setHDRKind(kind)
                    sheet.selectBitDepth(8)
                    XCTAssertEqual(sheet.bitDepths, kind == .gainMap ? [8, 10] : [10])
                    XCTAssertEqual(try sheet.effectivePreset.validated().effectiveBitDepth, kind == .gainMap ? 8 : 10)
                }
            }
        }
    }

    func testSliceWindowInheritsOnlyPhotoEncodingAndIsolatesBothRanges() async throws {
        _ = NSApplication.shared
        let store = ExportSheetFooterTests.MemoryDraftStore()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let source = root.appendingPathComponent("pano.dng")
        let item = ExportItem(id: "pano", name: "pano", sourceURL: source)
        let photo = ExportSheetModel(draftStore: store)
        photo.selectOutputTab(hdr: false) // Leaves an older 8-bit HDR tab behind.
        photo.selectFormat(.jpeg)
        photo.setQuality(0.95)
        photo.selectOutputTab(hdr: true)
        photo.preset = ExportPreset(format: .heic, longEdge: 2048, quality: 0.85, bitDepth: 10,
            colorSpace: .displayP3, hdr: HDRExport(gainMap: .apple, halfSize: true), writeXMP: true,
            nameTemplate: "photo-{seq}", ppi: 300, subfolder: "private", watermarkText: "photo")
        photo.outputDirectory = root.appendingPathComponent("Exports")
        photo.saveDraftOnClose()
        let snapshot = store.values

        let model = SocialMediaSliceModel(items: [item], photoDrafts: store, hdrPreview: true)
        let window = TestWindows.make(contentRect: NSRect(x: 0, y: 0, width: 880, height: 680),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        model.window = window
        model.preparing = false
        model.sizes[item.id] = .init(width: 6000, height: 3000)
        defer { model.close(); window.close() }
        TestWindows.show(window, key: true)
        let initial = model.settings
        XCTAssertEqual(initial.exportPreset.format, .heic)
        XCTAssertEqual(initial.exportPreset.bitDepth, 10)
        XCTAssertEqual(initial.exportPreset.hdr, photo.preset.hdr)
        XCTAssertEqual(initial.exportPreset.colorSpace, photo.preset.colorSpace)
        XCTAssertEqual(initial.exportPreset.quality, 0.85)
        XCTAssertEqual(initial.exportPreset.metadataLevel, .none)
        XCTAssertFalse(initial.exportPreset.writeXMP)
        XCTAssertNil(initial.exportPreset.ppi)
        XCTAssertTrue(initial.exportPreset.watermarkText.isEmpty)
        XCTAssertTrue(initial.exportPreset.subfolder.isEmpty)
        model.requestExport()
        let options = try XCTUnwrap(model.exportOptions)
        XCTAssertEqual(options.outputDirectory.standardizedFileURL, root.standardizedFileURL)
        XCTAssertEqual(options.preset.destination, .sourceFolder)
        XCTAssertEqual(options.preset.sizingMode, .none)
        XCTAssertNil(options.preset.longEdge)
        XCTAssertEqual(options.bitDepths, [8, 10])
        XCTAssertEqual(options.effectivePreset.effectiveBitDepth, 10)
        XCTAssertEqual(options.sliceOutputExample?.lastPathComponent, "pano_slice_001.heic")
        options.preset.destination = .chosenFolder
        options.preset.watermarkText = "slice"
        options.selectOutputTab(hdr: false)
        XCTAssertEqual(options.preset.format, .jpeg)
        XCTAssertEqual(options.bitDepths, [8])
        XCTAssertEqual(options.preset.quality, 0.95)
        XCTAssertFalse(options.effectivePreset.isHDR)
        options.selectFormat(.png)
        options.selectBitDepth(16)
        options.selectOutputTab(hdr: true)
        XCTAssertEqual(options.effectivePreset.effectiveBitDepth, 10)
        XCTAssertEqual(options.preset.hdr, photo.preset.hdr)
        XCTAssertEqual(options.preset.destination, .chosenFolder)
        XCTAssertEqual(options.preset.watermarkText, "slice")
        XCTAssertEqual(options.preset.metadataLevel, .none)
        options.selectBitDepth(8)
        options.selectOutputTab(hdr: false)
        XCTAssertEqual(options.effectivePreset.effectiveBitDepth, 16)
        options.onClose?()
        XCTAssertEqual(model.settings, initial)
        try await Task.sleep(for: .milliseconds(400))
        model.requestExport()
        let reopened = try XCTUnwrap(model.exportOptions)
        XCTAssertEqual(reopened.preset.bitDepth, 10)
        reopened.selectOutputTab(hdr: false)
        XCTAssertEqual(reopened.preset.format, .jpeg)
        reopened.onClose?()
        XCTAssertEqual(store.values, snapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testWindowLoadsSelectedPhotosKeepsPerPhotoFillAndRendersLayout() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("photons-slice-ui-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let synthetic = directory.appendingPathComponent("panorama.jpg")
        try Exporter.write(fixture(), to: synthetic, options: .init())
        let source = ProcessInfo.processInfo.environment["PHOTONS_SLICE_PHOTO"].map { URL(fileURLWithPath: $0) } ?? synthetic
        let items = [ExportItem(id: "first", name: "first", edit: .neutral, sourceURL: source),
                     ExportItem(id: "second", name: "second", edit: .neutral, sourceURL: synthetic)]
        let controller = SocialMediaSliceWindowController(items: items)
        let window = try XCTUnwrap(controller.window)
        TestWindows.adopt(window)
        defer { controller.close() }
        controller.model.settings.dynamicRange = .sdr
        TestWindows.show(window, key: true)
        let limit = Date().addingTimeInterval(40)
        while (controller.model.preparing || controller.model.previewLoading) && Date() < limit {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertFalse(controller.model.preparing)
        XCTAssertNotNil(controller.model.preview, controller.model.currentError ?? "preview missing")
        XCTAssertNotNil(controller.model.layout)
        controller.model.currentFill = 55
        controller.model.select(1)
        controller.model.currentFill = 60
        controller.model.select(0)
        XCTAssertEqual(controller.model.currentFill, 55)
        XCTAssertEqual(controller.model.fills["second"], 60)
        let content = try XCTUnwrap(window.contentView)
        for size in [NSSize(width: 1100, height: 820), NSSize(width: 880, height: 660)] {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(content.fittingSize.width, size.width + 1)
        }
        if let path = ProcessInfo.processInfo.environment["PHOTONS_SLICE_SCREENSHOT"] {
            window.setContentSize(NSSize(width: 1100, height: 820))
            let limit = Date().addingTimeInterval(20)
            while controller.model.previewLoading && Date() < limit { try await Task.sleep(nanoseconds: 30_000_000) }
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 150_000_000)
            let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
        }
        // Only the sheet's authorized confirmation may start writing. The optional fixture
        // stays read-only, with both modes directed to this test's temporary folder.
        controller.model.settings.width = 1800; controller.model.settings.height = 2400
        controller.model.clampFills()
        for mode in SliceDynamicRange.allCases where mode != .hdr || SliceDynamicRange.hdrAvailable {
            controller.model.requestExport(currentOnly: true)
            let options = try XCTUnwrap(controller.model.exportOptions)
            let sheet = try XCTUnwrap(window.attachedSheet)
            XCTAssertFalse(controller.model.exporting)
            XCTAssertEqual(options.sliceSources, [source])
            XCTAssertEqual(options.selectionCount, controller.model.layout?.count)
            let parent = directory.appendingPathComponent(mode.rawValue)
            options.outputDirectory = parent
            options.preset.destination = .chosenFolder
            let format: ExportFormat = mode == .hdr ? .heic : .png
            options.selectOutputTab(hdr: mode == .hdr)
            if mode == .hdr {
                options.selectFormat(.jpeg)
                XCTAssertEqual(options.bitDepths, [8])
                try await Task.sleep(for: .milliseconds(200))
            }
            options.selectFormat(format)
            options.setQuality(0.48)
            options.preset.colorSpace = .displayP3
            if mode == .hdr {
                options.setHDRKind(.gainMap)
                options.hdrGainMap = .apple
                XCTAssertEqual(options.bitDepths, [8, 10])
            }
            let depth = mode == .hdr ? 10 : 16
            options.selectBitDepth(depth)
            XCTAssertEqual(controller.model.previewMode, mode)
            try await Task.sleep(for: .milliseconds(400))
            let form = try XCTUnwrap(sheet.contentView)
            form.layoutSubtreeIfNeeded()
            XCTAssertEqual(form.bounds.width, ExportRowGrid.panelWidth, accuracy: 1)
            XCTAssertGreaterThan(form.bounds.height, 400)
            func qualityField(in view: NSView) -> NumberTextField? {
                if let field = view as? NumberTextField, field.accessibilityIdentifier() == "export.quality" { return field }
                for child in view.subviews {
                    if let match = qualityField(in: child) { return match }
                }
                return nil
            }
            if format.supportsQuality {
                XCTAssertEqual(qualityField(in: form)?.stringValue, "48")
            } else {
                XCTAssertNil(qualityField(in: form))
            }
            if let path = ProcessInfo.processInfo.environment["PHOTONS_SLICE_OPTIONS_SCREENSHOT"] {
                let rep = try XCTUnwrap(form.bitmapImageRepForCachingDisplay(in: form.bounds))
                form.cacheDisplay(in: form.bounds, to: rep)
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: path + "-\(mode.rawValue).png"))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: parent.path))
            options.onExportRequest?()
            XCTAssertNil(controller.model.exportOptions)
            XCTAssertTrue(controller.model.exporting)
            let exportLimit = Date().addingTimeInterval(120)
            while controller.model.exporting && Date() < exportLimit { try await Task.sleep(nanoseconds: 30_000_000) }
            XCTAssertFalse(controller.model.exporting)
            XCTAssertNil(controller.model.error)
            let output = try XCTUnwrap(controller.model.lastOutputs.first)
            XCTAssertEqual(output, SocialMediaSliceExporter.outputDirectory(source: source, parent: parent))
            let manifest = try JSONDecoder().decode(SliceManifest.self, from: Data(contentsOf: output.appendingPathComponent("slices.json")))
            XCTAssertEqual(manifest.settings.dynamicRange, mode)
            XCTAssertEqual(manifest.settings.exportPreset.colorSpace, .displayP3)
            XCTAssertEqual(manifest.settings.exportPreset.bitDepth, depth)
            XCTAssertEqual(manifest.settings.quality, 48)
            XCTAssertEqual(manifest.files.count, controller.model.layout?.count)
            XCTAssertEqual(manifest.hdr != nil, mode == .hdr)
            for name in manifest.files {
                let url = output.appendingPathComponent(name)
                XCTAssertEqual(url.pathExtension, format.fileExtension)
                let io = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
                XCTAssertEqual(CGImageSourceGetType(io) as String?, format.utType.identifier)
                let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(io, 0, nil) as? [CFString: Any])
                XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 1800)
                XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 2400)
                XCTAssertEqual(properties[kCGImagePropertyDepth] as? Int, depth)
                if mode == .hdr {
                    XCTAssertNotNil(CGImageSourceCopyAuxiliaryDataInfoAtIndex(io, 0, kCGImageAuxiliaryDataTypeHDRGainMap))
                }
                XCTAssertEqual(properties[kCGImagePropertyProfileName] as? String, "Display P3")
            }
        }
    }

    func testSelectionSheetCancellationDuplicateFoldersAndSourceRelativeExport() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("photons-slice-options-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let items = try ["one", "two"].map { id in
            let url = directory.appendingPathComponent("\(id)/portrait.jpg")
            try Exporter.write(fixture(width: 90, height: 120), to: url, options: .init())
            return ExportItem(id: id, name: "portrait", edit: .neutral, sourceURL: url)
        }
        let controller = SocialMediaSliceWindowController(items: items)
        let window = try XCTUnwrap(controller.window)
        TestWindows.show(window, key: true)
        defer { controller.close() }
        let model = controller.model
        let limit = Date().addingTimeInterval(30)
        while model.preparing && Date() < limit { try await Task.sleep(for: .milliseconds(30)) }
        model.settings.width = 1800
        model.settings.height = 2400
        model.currentFill = 55
        model.select(1)
        model.currentFill = 65
        let original = model.settings
        model.requestExport(currentOnly: true)
        let discarded = try XCTUnwrap(model.exportOptions)
        XCTAssertEqual(discarded.sliceSources, [try XCTUnwrap(items[1].sourceURL)])
        discarded.setHDR(false)
        discarded.selectFormat(.tiff)
        discarded.onClose?()
        XCTAssertEqual(model.settings, original)
        XCTAssertNil(model.exportOptions)
        try await Task.sleep(for: .milliseconds(400))
        model.requestExport()
        let options = try XCTUnwrap(model.exportOptions)
        discarded.onExportRequest?()
        XCTAssertFalse(model.exporting)
        XCTAssertEqual(options.sliceSources, items.compactMap(\.sourceURL))
        XCTAssertEqual(options.preset.destination, .sourceFolder)
        XCTAssertEqual(options.selectionCount, 2)
        options.preset.destination = .chosenFolder
        options.outputDirectory = directory
        options.setHDR(false)
        options.selectFormat(.jpeg)
        options.onExportRequest?()
        XCTAssertNotNil(options.errorText)
        XCTAssertTrue(model.exportOptions === options)
        XCTAssertFalse(model.exporting)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("slice_portrait").path))
        options.preset.destination = .sourceFolder
        XCTAssertNil(options.errorText)
        let first = try XCTUnwrap(options.sliceOutputExample).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        let keep = first.appendingPathComponent("note.txt")
        try Data("keep".utf8).write(to: keep)
        let sheet = try XCTUnwrap(window.attachedSheet)
        options.onExportRequest?()
        let alert = try XCTUnwrap(sheet.attachedSheet)
        XCTAssertFalse(model.exporting)
        sheet.endSheet(alert, returnCode: .alertSecondButtonReturn)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(model.exportOptions === options)
        XCTAssertFalse(model.exporting)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: first.path), ["note.txt"])
        options.onExportRequest?()
        sheet.endSheet(try XCTUnwrap(sheet.attachedSheet), returnCode: .alertFirstButtonReturn)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(model.exporting)
        let exportLimit = Date().addingTimeInterval(60)
        while model.exporting && Date() < exportLimit { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertNil(model.error)
        XCTAssertEqual(try Data(contentsOf: keep), Data("keep".utf8))
        XCTAssertEqual(model.lastOutputs.count, 2)
        for (index, item) in items.enumerated() {
            let folder = SocialMediaSliceExporter.outputDirectory(source: try XCTUnwrap(item.sourceURL))
            let data = try Data(contentsOf: folder.appendingPathComponent("slices.json"))
            let manifest = try JSONDecoder().decode(SliceManifest.self, from: data)
            XCTAssertEqual(manifest.settings.fill, index == 0 ? 55 : 65)
            XCTAssertEqual(manifest.files, ["portrait_slice_001.jpg"])
            XCTAssertNil(manifest.hdr)
        }
    }

    private func fixture(width: Int = 480, height: Int = 180) -> DisplayImage {
        var pixels = [Float16](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                pixels[o] = y < height / 2 ? 0.8 : 0.1
                pixels[o+1] = 0.2
                pixels[o+2] = y < height / 2 ? 0.1 : 0.8
            }
        }
        return DisplayImage(width: width, height: height, rgba: pixels, primaries: .sRGB, bitDepth: 8)
    }
}
