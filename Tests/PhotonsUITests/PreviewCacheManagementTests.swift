import XCTest
import AppKit
import SwiftUI
import PhotonsCatalog
import PhotonsCore
@testable import PhotonsUI

@MainActor
final class PreviewCacheManagementTests: XCTestCase {
    func testQueuedPreparationStopsWhenUserClearsPreviews() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("preview-preparation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = try ThumbnailCache(root: root.appendingPathComponent("thumbs"))
        let provider = ThumbnailProvider(cache: cache)
        let asset = Asset(id: "photo", sourceRootId: "root", relPath: "photo.dng", filename: "photo.dng",
                          ext: "dng", kind: .raw, size: 1, mtime: 0, contentHash: "photo", width: 100, height: 80)
        let task = BackgroundTask("Prepare")
        var finished = false
        let preparation = PreviewPreparation(task: task, provider: provider,
                                             assets: [asset], source: { _ in root.appendingPathComponent("photo.dng") }) { finished = true }
        try PreviewCacheStorage.clear(in: root)
        preparation.start()
        XCTAssertTrue(finished)
        XCTAssertEqual(task.state, .cancelled)
        XCTAssertEqual(provider.service.stats().requests, 0)
    }

    func testOfflinePhotoReusesDiskAndClearInvalidatesProviderMemory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("preview-offline-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = try ThumbnailCache(root: root.appendingPathComponent("thumbs"))
        let asset = Asset(id: "photo", sourceRootId: "root", relPath: "photo.dng", filename: "photo.dng",
                          ext: "dng", kind: .raw, size: 1, mtime: 0, contentHash: "photo", width: 100, height: 80)
        let key = ThumbKey.preview(contentHash: asset.contentHash, tier: .t256)
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 10, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(CGColor(gray: 0.5, alpha: 1)); bitmap.fill(CGRect(x: 0, y: 0, width: 10, height: 8))
        try cache.store(image: XCTUnwrap(bitmap.makeImage()), for: key)
        let provider = ThumbnailProvider(cache: cache)
        let delivered = expectation(description: "offline preview")
        _ = provider.request(index: 0, asset: asset, fileURL: nil, tier: .t256) { _, _, image in
            XCTAssertNotNil(image); delivered.fulfill()
        }
        wait(for: [delivered], timeout: 5)
        XCTAssertEqual(provider.service.stats().missGenerated, 0)
        XCTAssertNotNil(provider.memoryImage(for: key))
        try PreviewCacheStorage.clear(in: root)
        XCTAssertNil(provider.memoryImage(for: key))
        XCTAssertNil(provider.placeholderImage(contentHash: asset.contentHash))
    }

    func testOfflineFallbackUsesOnlyThisPhotosBytesAndNeverFillsTheCurrentKey() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("offline-fallback-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = try ThumbnailCache(root: root.appendingPathComponent("thumbs"))
        let provider = ThumbnailProvider(cache: cache)
        let asset = Asset(id: "photo", sourceRootId: "root", relPath: "photo.dng", filename: "photo.dng",
                          ext: "dng", kind: .raw, size: 1, mtime: 0, contentHash: "abcd-photo", width: 100, height: 80)
        var edit = EditModel.neutral
        edit.light.exposure = 1
        let wanted = ThumbnailProvider.browserKey(for: asset, document: edit)
        let previous = ThumbnailProvider.hdJPEGKey(for: asset, document: .neutral)
        let neighbour = ThumbKey.hdJPEG(contentHash: "abcd-other", document: .neutral)
        XCTAssertEqual(cache.url(for: previous).deletingLastPathComponent(),
                       cache.url(for: neighbour).deletingLastPathComponent())
        func seed(_ key: ThumbKey, width: Int) throws {
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: 8, bitsPerComponent: 8,
                                                 bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            try cache.store(image: XCTUnwrap(bitmap.makeImage()), for: key)
        }
        func check(_ width: Int?) {
            let done = expectation(description: "offline cell")
            provider.request(index: 0, asset: asset, fileURL: nil, document: edit, tier: .t256,
                             spec: .hdJPEG, display: ImageSize(width: 64, height: 64)) { _, key, image in
                XCTAssertEqual(key, wanted)
                XCTAssertEqual(image?.width, width)
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
            XCTAssertEqual(provider.cachedCanvasPlaceholder(for: asset, document: edit, offline: true)?.width, width)
            XCTAssertNil(provider.memoryImage(for: wanted))
            XCTAssertFalse(cache.exists(wanted))
        }
        provider.service.isPaused = true
        XCTAssertFalse(provider.warmHDPreview(for: asset, fileURL: nil, document: edit))
        XCTAssertEqual(provider.stats.warmRequests, 0)
        try seed(neighbour, width: 12)
        check(nil)
        try seed(.preview(for: asset, tier: .t256), width: 16)
        check(16)
        try seed(previous, width: 24)
        check(24)
        XCTAssertEqual(provider.cachedCanvasPlaceholder(for: asset, document: edit)?.width, 16)
        provider.service.isPaused = false
        XCTAssertEqual(provider.serviceStats.missGenerated, 0)
        XCTAssertEqual(provider.serviceStats.missFailed, 0)
        XCTAssertEqual(provider.serviceStats.writes, 0)
        XCTAssertTrue(cache.exists(previous))
        XCTAssertTrue(cache.exists(neighbour))
        try seed(wanted, width: 32)
        XCTAssertEqual(provider.cachedCanvasPlaceholder(for: asset, document: edit)?.width, 32)
    }

    func testSettingsAndSliderRenderInRealHostingViews() throws {
        let settings = NSHostingView(rootView: PreviewCacheSettingsView().padding(24).frame(width: 510, height: 450, alignment: .topLeading).background(Color(nsColor: StudioTheme.raised)))
        let sliders = NSHostingView(rootView: VStack(spacing: 16) {
            ForEach(SliderShape.allCases, id: \.self) { shape in
                InspectorView.shapeSlider(.constant(50), in: 0...100, shape: shape, onEditingChanged: { _ in })
            }
        }.padding(24).frame(width: 320, height: 150).background(Color(nsColor: StudioTheme.raised)))
        for (view, name, size) in [(settings as NSView, "cache-settings", NSSize(width: 510, height: 450)),
                                   (sliders as NSView, "adjustment-sliders", NSSize(width: 320, height: 150))] {
            view.frame = NSRect(origin: .zero, size: size)
            let window = TestWindows.make(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = view
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            XCTAssertGreaterThan(rep.pixelsWide, 0)
            if ProcessInfo.processInfo.environment["PHOTONS_UI_POLISH_SNAPSHOTS"] == "1" {
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "/tmp/photons-\(name).png"))
            }
            window.close()
        }
    }
}
