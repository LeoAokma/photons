import XCTest
import AppKit
import SwiftUI
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import GRDB
import PhotonsCatalog
import PhotonsCore
import PhotonsLocalization
import PhotonsPanorama
@testable import PhotonsUI

/// 792 — window acceptance: real NSWindow presentation, initial state machine, projection / auto-crop
/// render path, compose + import + selection, real end-to-end DNG, failure/cancel paths and reuse.
@MainActor
final class PanoramaWindowUITests: XCTestCase {

    private var workDir: URL!
    private var src: URL!
    private var packageURL: URL!
    private var catalog: Catalog!
    private var session: CatalogSession!
    private var root: SourceRoot!
    private var controllers: [PanoramaWindowController] = []
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-pano792-win-\(UUID().uuidString)", isDirectory: true)
        src = workDir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for controller in controllers {
            controller.model?.windowDidClose()
            controller.window?.orderOut(nil)
            controller.window?.close()
        }
        controllers.removeAll()
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
        try? FileManager.default.removeItem(at: workDir)
    }

    // MARK: - fixtures

    private final class MemoryStore: FilterPersistence.Store, PhotoSortPreferences.Store {
        var filters: [String: String] = [:]
        var sort: [String: String] = [:]
        func storedFilterJSON(forKey key: String) -> String? { filters[key] }
        func storeFilterJSON(_ json: String, forKey key: String) { filters[key] = json }
        func removeFilterJSON(forKey key: String) { filters[key] = nil }
        func sortOrderRaw(forKey key: String) -> String? { sort[key] }
        func storeSortOrderRaw(_ raw: String?, forKey key: String) { sort[key] = raw }
    }

    private func makeSession(files: [(name: String, write: (URL) throws -> Void)]) throws -> [Asset] {
        packageURL = workDir.appendingPathComponent("S792.\(LibraryLayout.packageExtension)", isDirectory: true)
        let setup = try Catalog.create(at: packageURL)
        catalog = setup
        root = try setup.ensureRoot(for: src, mode: .reference)

        var assets: [Asset] = []
        for (i, file) in files.enumerated() {
            let url = src.appendingPathComponent(file.name)
            try file.write(url)
            let ext = (file.name as NSString).pathExtension.lowercased()
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
                .flatMap { $0 } ?? 1
            let asset = Asset(sourceRootId: root.id, relPath: file.name, filename: file.name,
                              ext: ext, kind: AssetKind.detect(ext) ?? .jpeg,
                              size: size, mtime: 0, contentHash: UUID().uuidString,
                              width: 360, height: 240,
                              captureTime: String(format: "2026-01-01T10:%02d:00Z", i),
                              captureLocalDate: "2026-01-01 10:00",
                              cameraModel: "TEST", cameraKey: "test")
            try setup.dbQueue.write { db in try asset.insert(db) }
            assets.append(asset)
        }

        let store = MemoryStore()
        let s = CatalogSession(filterStore: store, sortPreferenceStore: store,
                               remembersRecentLibrary: false)
        try s.open(packageURL)
        s.setSortOrder(.oldestFirst)
        session = s
        return assets
    }

    private func makeTinySession(count: Int = 3,
                                 names: [String]? = nil) throws -> [Asset] {
        let fileNames = names ?? (0 ..< count).map { String(format: "IMG_%04d.jpg", $0) }
        return try makeSession(files: fileNames.map { name in
            (name, { url in try Data([0x00]).write(to: url) })
        })
    }

    // MARK: - fake session / factory

    private struct RenderCall: Equatable {
        let projection: RotationPanoramaProjection
        let autoCrop: Bool
    }

    private struct ComposeCall: Equatable {
        let url: URL
        let projection: RotationPanoramaProjection
        let autoCrop: Bool
    }

    private final class FakePanoramaSession: PanoramaPreviewSessionProtocol {
        let defaultProjection: RotationPanoramaProjection
        let residualPixels: Double
        private let lock = NSLock()
        private var _renderCalls: [RenderCall] = []
        private var _composeCalls: [ComposeCall] = []
        private var _composeStarted = false
        private var _observedCancellation = false
        private var _lastComposeCancellation: PanoramaCancellation?

        var renderError: Error?
        var composeError: Error?
        var renderHook: ((RotationPanoramaProjection, Bool) -> Void)?
        var composeHook: ((PanoramaCancellation, (String) -> Void) throws -> Void)?

        init(defaultProjection: RotationPanoramaProjection = .cylindrical,
             residualPixels: Double = 1.25) {
            self.defaultProjection = defaultProjection
            self.residualPixels = residualPixels
        }

        var renderCalls: [RenderCall] { lock.lock(); defer { lock.unlock() }; return _renderCalls }
        var composeCalls: [ComposeCall] { lock.lock(); defer { lock.unlock() }; return _composeCalls }
        var composeStarted: Bool { lock.lock(); defer { lock.unlock() }; return _composeStarted }
        var observedCancellation: Bool { lock.lock(); defer { lock.unlock() }; return _observedCancellation }
        var lastComposeCancellation: PanoramaCancellation? {
            lock.lock(); defer { lock.unlock() }; return _lastComposeCancellation
        }

        func markComposeStarted(_ token: PanoramaCancellation?) {
            lock.lock()
            _composeStarted = true
            _lastComposeCancellation = token
            lock.unlock()
        }

        func markObservedCancellation() {
            lock.lock(); _observedCancellation = true; lock.unlock()
        }

        func render(projection: RotationPanoramaProjection, autoCrop: Bool,
                    cancellation: PanoramaCancellation,
                    progress: @escaping (String) -> Void) throws -> PanoramaPreviewRenderResult {
            try cancellation.check()
            lock.lock(); _renderCalls.append(RenderCall(projection: projection, autoCrop: autoCrop))
            lock.unlock()
            if let renderHook { renderHook(projection, autoCrop) }
            try cancellation.check()
            if let renderError { throw renderError }
            let previewWidth = autoCrop ? 190 : 220
            let previewHeight = autoCrop ? 90 : 110
            let seed: UInt8
            switch projection {
            case .perspective: seed = 40
            case .cylindrical: seed = 80
            case .spherical: seed = 120
            }
            let image = Self.makeImage(width: previewWidth, height: previewHeight,
                                       fill: seed &+ (autoCrop ? 1 : 0))
            let baseHFOV: Double
            switch projection {
            case .perspective: baseHFOV = 60
            case .cylindrical: baseHFOV = 80
            case .spherical: baseHFOV = 110
            }
            return PanoramaPreviewRenderResult(
                image: image,
                outputWidth: autoCrop ? 820 : 1000,
                outputHeight: autoCrop ? 480 : 600,
                hfovDegrees: autoCrop ? baseHFOV * 0.8 : baseHFOV,
                vfovDegrees: autoCrop ? 30 : 40,
                autoCropped: autoCrop)
        }

        func compose(to url: URL, projection: RotationPanoramaProjection, autoCrop: Bool,
                     cancellation: PanoramaCancellation,
                     progress: @escaping (String) -> Void) throws -> RotationPanoramaComposeResult {
            try cancellation.check()
            lock.lock()
            _composeCalls.append(ComposeCall(url: url, projection: projection,
                                             autoCrop: autoCrop))
            _composeStarted = true
            _lastComposeCancellation = cancellation
            lock.unlock()
            if let composeHook {
                do {
                    try composeHook(cancellation, progress)
                } catch {
                    if error is CancellationError { markObservedCancellation() }
                    throw error
                }
            }
            try cancellation.check()
            if let composeError { throw composeError }
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data([0xAA]).write(to: url)
            progress("步骤")
            return RotationPanoramaComposeResult(width: autoCrop ? 820 : 1000,
                                                 height: autoCrop ? 480 : 600,
                                                 projection: projection,
                                                 autoCropped: autoCrop)
        }

        static func makeImage(width: Int, height: Int, fill: UInt8) -> CGImage {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            for p in 0 ..< (width * height) {
                bytes[p * 4] = fill
                bytes[p * 4 + 1] = UInt8((Int(fill) * 2) & 0xFF)
                bytes[p * 4 + 2] = UInt8((Int(fill) + 40) & 0xFF)
                bytes[p * 4 + 3] = 255
            }
            let data = Data(bytes)
            let provider = CGDataProvider(data: data as CFData)!
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            return CGImage(width: width, height: height,
                           bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: width * 4, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: false,
                           intent: .defaultIntent)!
        }
    }

    private final class FakeSessionFactory {
        private let lock = NSLock()
        private var _session: PanoramaPreviewSessionProtocol?
        private var _error: Error?
        private var _calls = 0
        private var _urls: [[URL]] = []
        private var _options: [RotationPanoramaOptions] = []
        private var _tokens: [PanoramaCancellation] = []
        private var _progressClosure: ((String) -> Void)?
        private var _factoryExited = false

        var gate: DispatchSemaphore?
        var progressLinesOnCall: [String] = []

        init(session: PanoramaPreviewSessionProtocol? = nil, error: Error? = nil) {
            _session = session
            _error = error
        }

        var callCount: Int { lock.lock(); defer { lock.unlock() }; return _calls }
        var urlsSeen: [[URL]] { lock.lock(); defer { lock.unlock() }; return _urls }
        var optionsSeen: [RotationPanoramaOptions] { lock.lock(); defer { lock.unlock() }; return _options }
        var lastToken: PanoramaCancellation? { lock.lock(); defer { lock.unlock() }; return _tokens.last }
        var factoryExited: Bool { lock.lock(); defer { lock.unlock() }; return _factoryExited }

        func emitProgress(_ line: String) {
            lock.lock()
            let closure = _progressClosure
            lock.unlock()
            closure?(line)
        }

        private func waitGate(_ gate: DispatchSemaphore,
                              cancellation: PanoramaCancellation) throws {
            while gate.wait(timeout: .now() + 0.01) == .timedOut {
                try cancellation.check()
            }
        }

        func make() -> PanoramaPreviewSessionFactory {
            { [weak self] urls, options, cancellation, progress in
                guard let self else { throw PanoramaFailure("factory gone") }
                self.lock.lock()
                self._calls += 1
                self._urls.append(urls)
                self._options.append(options)
                self._tokens.append(cancellation)
                self._progressClosure = progress
                let gate = self.gate
                let lines = self.progressLinesOnCall
                let session = self._session
                let error = self._error
                self.lock.unlock()
                defer {
                    self.lock.lock(); self._factoryExited = true; self.lock.unlock()
                }
                for line in lines { progress(line) }
                try cancellation.check()
                if let gate { try self.waitGate(gate, cancellation: cancellation) }
                try cancellation.check()
                if let error { throw error }
                guard let session else { throw PanoramaFailure("no fake session") }
                return session
            }
        }
    }

    private struct ImportCall {
        let url: URL
        let assetID: String
    }

    private final class ImportRecorder {
        private let lock = NSLock()
        private var _calls: [ImportCall] = []
        var result: String? = "NEWID"

        var calls: [ImportCall] { lock.lock(); defer { lock.unlock() }; return _calls }

        func handler() -> PanoramaImportHandler {
            { [weak self] url, asset in
                guard let self else { return nil }
                self.lock.lock()
                self._calls.append(ImportCall(url: url, assetID: asset.id))
                let result = self.result
                self.lock.unlock()
                return result
            }
        }
    }

    // MARK: - hosting helpers

    private func deps(factory: FakeSessionFactory,
                      offscreen: Bool = true) -> PanoramaComposeDependencies {
        var d = PanoramaComposeDependencies()
        d.offscreenForTesting = offscreen
        d.sessionFactory = factory.make()
        return d
    }

    private func present(_ assets: [Asset],
                         dependencies: PanoramaComposeDependencies) throws -> (PanoramaWindowController, PanoramaComposeModel) {
        let controller = PanoramaWindowController()
        controllers.append(controller)
        controller.present(session: session, assets: assets, dependencies: dependencies)
        let model = try XCTUnwrap(controller.model)
        return (controller, model)
    }

    private func pump(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    @discardableResult
    private func pumpUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    private func allViews(in root: NSView) -> [NSView] {
        var out: [NSView] = [root]
        for child in root.subviews { out += allViews(in: child) }
        return out
    }

    private func probe(_ id: String, in root: NSView) throws -> PanoramaProbe {
        let match = allViews(in: root).compactMap { $0 as? PanoramaProbe }.first { $0.rowID == id }
        return try XCTUnwrap(match, "no probe \(id); probes="
            + allViews(in: root).compactMap { ($0 as? PanoramaProbe)?.rowID }.joined(separator: ","))
    }

    private func segmentedControl(in root: NSView) throws -> NSSegmentedControl {
        let labels = [Loc.t("透视"), Loc.t("球面"), Loc.t("圆柱")]
        let controls = allViews(in: root).compactMap { $0 as? NSSegmentedControl }
        let match = controls.first { control in
            (0 ..< control.segmentCount).compactMap { control.label(forSegment: $0) } == labels
        }
        return try XCTUnwrap(match, "no projection segmented control; labels="
            + controls.map { c in
                (0 ..< c.segmentCount).compactMap { c.label(forSegment: $0) }.joined(separator: "/")
            }.joined(separator: ","))
    }

    private func hostView(_ controller: PanoramaWindowController) throws -> NSView {
        let host = try XCTUnwrap(controller.window?.contentView)
        host.layoutSubtreeIfNeeded()
        pump(0.05)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func makeInteractive(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    }

    private func selectSegment(_ index: Int, in control: NSSegmentedControl) {
        control.selectedSegment = index
        _ = control.sendAction(control.action, to: control.target)
    }

    private func click(at point: NSPoint, in window: NSWindow) {
        let timestamp = ProcessInfo.processInfo.systemUptime
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                      modifierFlags: [], timestamp: timestamp,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                    modifierFlags: [], timestamp: timestamp + 0.12,
                                    windowNumber: window.windowNumber, context: nil,
                                    eventNumber: 2, clickCount: 1, pressure: 0)
        guard let down, let up else { XCTFail("could not build click events"); return }
        window.sendEvent(down)
        pump(0.08)
        window.sendEvent(up)
        pump(0.15)
    }

    private func clickCenter(_ probe: PanoramaProbe, in window: NSWindow) {
        let point = probe.convert(NSPoint(x: probe.bounds.midX, y: probe.bounds.midY), to: nil)
        click(at: point, in: window)
    }

    private func clickCheckbox(_ probe: PanoramaProbe, in window: NSWindow) {
        let point = probe.convert(NSPoint(x: probe.bounds.minX + 7, y: probe.bounds.midY), to: nil)
        click(at: point, in: window)
    }

    private func readyWithFake(assets: [Asset],
                               fake: FakePanoramaSession,
                               queue: DispatchQueue? = nil,
                               configure: ((inout PanoramaComposeDependencies) -> Void)? = nil)
        throws -> (PanoramaWindowController, PanoramaComposeModel) {
        let factory = FakeSessionFactory(session: fake)
        var d = deps(factory: factory)
        if let queue { d.queue = queue }
        configure?(&d)
        let (controller, model) = try present(assets, dependencies: d)
        XCTAssertTrue(pumpUntil(3) { model.phase == .ready }, "fake session never became ready")
        return (controller, model)
    }

    // MARK: - ④ window presentation

    func testWindowPresentationFrameSizingAndLayout() throws {
        let assets = try makeTinySession(count: 3)
        let fake = FakePanoramaSession(defaultProjection: .cylindrical)
        let factory = FakeSessionFactory(session: fake)
        let d = deps(factory: factory)
        let (controller, model) = try present(assets, dependencies: d)

        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.title, "全景合成")
        XCTAssertEqual(window.minSize, NSSize(width: 720, height: 520))
        let hosting = try XCTUnwrap(window.contentViewController as? NSHostingController<PanoramaWindowView>)
        XCTAssertTrue(hosting.sizingOptions.isEmpty, "hosting.sizingOptions 必须为 []")
        XCTAssertEqual(window.frame.width, 1000, accuracy: 1.0)
        XCTAssertGreaterThanOrEqual(window.frame.height, 700, "窗口高度不得被 SwiftUI ideal 压扁")
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, 520)
        XCTAssertTrue(window.isVisible, "offscreen 窗口仍然 ordered in")
        XCTAssertTrue(window.collectionBehavior.contains(.transient))
        XCTAssertTrue(window.collectionBehavior.contains(.ignoresCycle))
        XCTAssertTrue(window.delegate === controller)
        XCTAssertEqual(window.frame.origin, NSPoint(x: -20000, y: -20000),
                       "offscreenForTesting 窗口位于 (-20000,-20000)")
        print("④ frame=\(window.frame) contentRect=\(window.contentRect(forFrameRect: window.frame)) "
              + "isVisible=\(window.isVisible) origin=\(window.frame.origin)")

        XCTAssertTrue(pumpUntil(3) { model.phase == .ready })
        let host = try hostView(controller)
        for id in ["panorama.stage", "panorama.projection", "panorama.autoCrop",
                   "panorama.status", "panorama.cancel", "panorama.compose"] {
            let probe = try self.probe(id, in: host)
            let rect = probe.convert(probe.bounds, to: host)
            print("④ \(id) rect=\(rect) host=\(host.bounds)")
            XCTAssertGreaterThan(rect.width, 0, "\(id) 宽度")
            XCTAssertGreaterThan(rect.height, 0, "\(id) 高度")
            XCTAssertTrue(host.bounds.insetBy(dx: -1, dy: -1).contains(rect),
                          "④ \(id) frame \(rect) 必须在 content 可见区域 \(host.bounds) 内")
        }
        let stage = try probe("panorama.stage", in: host)
        XCTAssertGreaterThan(stage.convert(stage.bounds, to: host).height, 200,
                             "预览舞台占据剩余高度")
        let segmented = try segmentedControl(in: host)
        XCTAssertEqual(segmented.segmentCount, 3)
    }

    // MARK: - ⑤ initial state machine

    func testInitialAnalyzingStateProgressMappingAndReadySummary() throws {
        let assets = try makeTinySession(count: 3)
        let fake = FakePanoramaSession(defaultProjection: .cylindrical)
        let factory = FakeSessionFactory(session: fake)
        let gate = DispatchSemaphore(value: 0)
        factory.gate = gate
        factory.progressLinesOnCall = ["解码 1/3"]
        let d = deps(factory: factory)
        let (controller, model) = try present(assets, dependencies: d)

        XCTAssertEqual(model.phase, .analyzing, "present 后立即是 analyzing")
        XCTAssertEqual(model.progressText, "正在分析照片…")
        XCTAssertEqual(controller.model === model, true)
        XCTAssertEqual(controller.window?.isVisible, true)
        XCTAssertTrue(pumpUntil(2) { factory.callCount == 1 })
        XCTAssertTrue(pumpUntil(1) { model.progressText == "正在分析照片 1/3…" })

        factory.emitProgress("特征检测 2/3")
        XCTAssertTrue(pumpUntil(1) { model.progressText == "正在对齐照片…" })
        factory.emitProgress("匹配与配准 1/2")
        XCTAssertTrue(pumpUntil(1) { model.progressText == "正在对齐照片…" })
        factory.emitProgress("拟合画布")
        XCTAssertTrue(pumpUntil(1) { model.progressText == "正在生成预览…" })
        factory.emitProgress("构建接缝")
        XCTAssertTrue(pumpUntil(1) { model.progressText == "正在生成预览…" })
        factory.emitProgress("估计曝光")
        XCTAssertTrue(pumpUntil(1) { model.progressText == "正在生成预览…" })
        factory.emitProgress("自定义进度行")
        XCTAssertTrue(pumpUntil(1) { model.progressText == "自定义进度行" })
        XCTAssertEqual(factory.urlsSeen.first?.map(\.lastPathComponent),
                       assets.map(\.filename))

        gate.signal()
        XCTAssertTrue(pumpUntil(3) { model.phase == .ready })
        XCTAssertNotNil(model.previewImage)
        XCTAssertEqual(model.projection, .cylindrical)
        XCTAssertTrue(model.autoCrop)
        XCTAssertEqual(fake.renderCalls, [RenderCall(projection: .cylindrical, autoCrop: true)])
        XCTAssertEqual(model.renderCallCount, 1)
        XCTAssertEqual(model.composeCallCount, 0)
        for piece in ["3 张照片", "输出", "×", "视角", "对齐"] {
            XCTAssertTrue(model.statusText.contains(piece), "statusText 缺「\(piece)」：\(model.statusText)")
        }
        XCTAssertEqual(model.statusText,
                       "3 张照片 · 输出 820 × 480 · 视角 64.0° × 30.0° · 对齐 1.25 px")
        XCTAssertEqual(model.progressText, "")
        print("⑤ ready status=\(model.statusText) renderCalls=\(fake.renderCalls)")
    }

    func testAnalysisFailureShowsStageMessageAndDisablesControls() throws {
        let assets = try makeTinySession(count: 3)
        let factory = FakeSessionFactory(
            error: PanoramaFailure("没有任何可用帧对：a.png、b.png"))
        let d = deps(factory: factory)
        let (controller, model) = try present(assets, dependencies: d)
        XCTAssertTrue(pumpUntil(3) {
            if case .failed = model.phase { return true }
            return false
        })
        guard case .failed(let message) = model.phase else {
            return XCTFail("expected failed, got \(model.phase)")
        }
        XCTAssertEqual(message, "没有任何可用帧对：a.png、b.png")
        XCTAssertNil(model.previewImage)

        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let failedProbe = try probe("panorama.failed", in: host)
        XCTAssertEqual(failedProbe.label, "无法合成全景", "舞台显示失败标题")
        let segmented = try segmentedControl(in: host)
        XCTAssertFalse(segmented.isEnabled, "failed 时投影禁用")
        let checkbox = try probe("panorama.autoCrop", in: host)
        clickCheckbox(checkbox, in: window)
        XCTAssertTrue(model.autoCrop, "failed 时复选框不响应")
        let composeProbe = try probe("panorama.compose", in: host)
        clickCenter(composeProbe, in: window)
        XCTAssertEqual(model.composeCallCount, 0, "failed 时合成按钮禁用")
        let cancelProbe = try probe("panorama.cancel", in: host)
        XCTAssertTrue(cancelProbe.bounds.width > 0)
        clickCenter(cancelProbe, in: window)
        XCTAssertTrue(pumpUntil(1) { controller.model == nil },
                      "取消按钮可点并关闭窗口")
        XCTAssertEqual(controller.window?.isVisible, false)
        print("⑤ failed message=\(message) controls disabled, cancel closes")
    }

    func testPreviewRenderFailureRollsBackAndFirstFrameFailureFails() throws {
        let assets = try makeTinySession(count: 3)
        let fake = FakePanoramaSession(defaultProjection: .cylindrical)
        let (controller, model) = try readyWithFake(assets: assets, fake: fake)
        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let control = try segmentedControl(in: host)
        let originalImage = try XCTUnwrap(model.previewImage)
        let originalStatus = model.statusText

        fake.renderError = PanoramaFailure("preview boom")
        selectSegment(0, in: control)
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.errorBanner != nil
        })
        XCTAssertEqual(model.errorBanner, "预览失败：preview boom")
        XCTAssertEqual(model.projection, .cylindrical, "失败后回滚到 lastGood projection")
        XCTAssertTrue(model.autoCrop)
        XCTAssertTrue(model.previewImage === originalImage, "失败后保留最后一次成功的预览")
        XCTAssertEqual(model.statusText, originalStatus)

        fake.renderError = nil
        selectSegment(0, in: control)
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.projection == .perspective
                && model.errorBanner == nil
        })
        XCTAssertFalse(model.previewImage === originalImage)
        XCTAssertEqual(model.renderCallCount, 3)

        // First render failing (no preview yet) goes straight to .failed.
        let failing = FakePanoramaSession(defaultProjection: .spherical)
        failing.renderError = PanoramaFailure("first frame failed")
        let factory = FakeSessionFactory(session: failing)
        let (_, failedModel) = try present(assets, dependencies: deps(factory: factory))
        XCTAssertTrue(pumpUntil(3) {
            if case .failed = failedModel.phase { return true }
            return false
        })
        XCTAssertEqual(failedModel.phase, .failed("first frame failed"))
        XCTAssertNil(failedModel.previewImage)
        XCTAssertEqual(failedModel.progressText, "")
    }

    // MARK: - ⑥ projection switching

    func testProjectionSwitchUsesLiveRenderPathWithoutCachingInUI() throws {
        let assets = try makeTinySession(count: 3)
        let fake = FakePanoramaSession(defaultProjection: .cylindrical)
        let (controller, model) = try readyWithFake(assets: assets, fake: fake)
        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let control = try segmentedControl(in: host)
        XCTAssertEqual((0 ..< control.segmentCount).compactMap { control.label(forSegment: $0) },
                       ["透视", "球面", "圆柱"])
        XCTAssertEqual(control.selectedSegment, 2, "默认投影圆柱对应第 3 段")
        let oldImage = try XCTUnwrap(model.previewImage)
        let oldStatus = model.statusText
        XCTAssertEqual(fake.renderCalls, [RenderCall(projection: .cylindrical, autoCrop: true)])

        selectSegment(0, in: control)
        XCTAssertEqual(model.projection, .perspective)
        XCTAssertEqual(model.phase, .rendering, "切换后先进入 rendering")
        XCTAssertTrue(model.previewImage === oldImage, "rendering 期间保留旧预览图")
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.renderCallCount == 2
        })
        XCTAssertEqual(fake.renderCalls, [
            RenderCall(projection: .cylindrical, autoCrop: true),
            RenderCall(projection: .perspective, autoCrop: true)
        ])
        let perspectiveImage = try XCTUnwrap(model.previewImage)
        XCTAssertFalse(perspectiveImage === oldImage, "预览图换成新图")
        XCTAssertNotEqual(model.statusText, oldStatus, "statusText 更新")
        XCTAssertTrue(model.statusText.contains("48.0"), "perspective 裁切后的 hfov=48.0：\(model.statusText)")

        // Switch back to the default projection: UI still asks the engine for a render.
        selectSegment(2, in: control)
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.renderCallCount == 3
        })
        XCTAssertEqual(fake.renderCalls.last, RenderCall(projection: .cylindrical, autoCrop: true))
        XCTAssertEqual(model.renderCallCount, 3, "UI 不自己缓存，回切仍发 render")
        XCTAssertFalse(model.previewImage === perspectiveImage)
        print("⑥ projection renderCalls=\(fake.renderCalls) status=\(model.statusText)")
    }

    func testStaleRenderResultDoesNotOverrideLatestSelection() throws {
        let assets = try makeTinySession(count: 3)
        let fake = FakePanoramaSession(defaultProjection: .cylindrical)
        let gate = DispatchSemaphore(value: 0)
        fake.renderHook = { projection, _ in
            if projection == .perspective {
                _ = gate.wait(timeout: .now() + 5)
            }
        }
        defer { gate.signal() }
        let concurrent = DispatchQueue(label: "photons.panorama.ui.stale-test",
                                       qos: .userInitiated, attributes: .concurrent)
        let (controller, model) = try readyWithFake(assets: assets, fake: fake,
                                                    queue: concurrent)
        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let control = try segmentedControl(in: host)

        selectSegment(0, in: control) // perspective starts, blocks on gate
        XCTAssertTrue(pumpUntil(2) {
            fake.renderCalls.count == 2 && model.phase == .rendering
        })
        selectSegment(1, in: control) // spherical while perspective still rendering
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.projection == .spherical
                && model.renderCallCount == 3
        })
        let sphericalImage = try XCTUnwrap(model.previewImage)
        let sphericalStatus = model.statusText
        gate.signal()
        pump(0.4)
        XCTAssertEqual(model.projection, .spherical)
        XCTAssertTrue(model.previewImage === sphericalImage, "旧请求的结果不得覆盖最新选择")
        XCTAssertEqual(model.statusText, sphericalStatus)
        XCTAssertEqual(model.phase, .ready)
        print("⑥ stale renderCalls=\(fake.renderCalls) final=\(model.projection.rawValue)")
    }

    // MARK: - ⑦ auto crop toggle

    func testAutoCropCheckboxTogglesAndUpdatesStatusViaRender() throws {
        let assets = try makeTinySession(count: 3)
        let fake = FakePanoramaSession(defaultProjection: .cylindrical)
        let (controller, model) = try readyWithFake(assets: assets, fake: fake)
        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        XCTAssertTrue(model.autoCrop, "默认自动裁切开")
        XCTAssertTrue(model.statusText.contains("820"))
        XCTAssertTrue(model.statusText.contains("480"))
        let croppedStatus = model.statusText

        let checkbox = try probe("panorama.autoCrop", in: host)
        clickCheckbox(checkbox, in: window)
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.renderCallCount == 2 && !model.autoCrop
        })
        XCTAssertEqual(fake.renderCalls.last,
                       RenderCall(projection: .cylindrical, autoCrop: false))
        XCTAssertTrue(model.statusText.contains("1000"))
        XCTAssertTrue(model.statusText.contains("600"))
        let uncroppedStatus = model.statusText
        XCTAssertNotEqual(uncroppedStatus, croppedStatus)

        let checkboxAgain = try probe("panorama.autoCrop", in: host)
        clickCheckbox(checkboxAgain, in: window)
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.renderCallCount == 3 && model.autoCrop
        })
        XCTAssertEqual(fake.renderCalls.last,
                       RenderCall(projection: .cylindrical, autoCrop: true))
        XCTAssertEqual(model.statusText, croppedStatus)

        // In composing phase the checkbox is disabled: clicking must not change autoCrop.
        let composeGate = DispatchSemaphore(value: 0)
        defer { composeGate.signal() }
        fake.composeHook = { _, _ in _ = composeGate.wait(timeout: .now() + 5) }
        model.compose()
        XCTAssertTrue(pumpUntil(2) { model.phase == .composing && fake.composeStarted })
        let beforeCount = model.renderCallCount
        let checkboxComposing = try probe("panorama.autoCrop", in: host)
        clickCheckbox(checkboxComposing, in: window)
        XCTAssertTrue(model.autoCrop, "composing 时复选框禁用")
        XCTAssertEqual(model.renderCallCount, beforeCount)
        print("⑦ cropped=\(croppedStatus) · uncropped=\(uncroppedStatus) · renderCalls=\(fake.renderCalls)")
    }

    // MARK: - ⑧ compose with fake importer

    func testComposeClickRunsComposeImportSelectsNewAssetAndClosesWindow() throws {
        let assets = try makeTinySession(count: 3, names: ["SHOT_0001.jpg", "SHOT_0002.jpg", "SHOT_0003.jpg"])
        var newAsset = Asset(id: "NEWID", sourceRootId: root.id,
                             relPath: "SHOT_0001-panorama.dng",
                             filename: "SHOT_0001-panorama.dng",
                             ext: "dng", kind: .raw, size: 1, mtime: 0,
                             contentHash: UUID().uuidString, width: 100, height: 50,
                             captureTime: "2026-01-01T11:00:00Z",
                             captureLocalDate: "2026-01-01 11:00")
        let originalFile = catalog.layout.originalsURL.appendingPathComponent(newAsset.relPath)
        try Data([0x00]).write(to: originalFile)
        try catalog.dbQueue.write { db in try newAsset.insert(db) }
        XCTAssertFalse(session.assets.contains { $0.id == newAsset.id })

        let fake = FakePanoramaSession(defaultProjection: .cylindrical)
        let composeGate = DispatchSemaphore(value: 0)
        defer { composeGate.signal() }
        fake.composeHook = { _, progress in
            progress("导出中")
            _ = composeGate.wait(timeout: .now() + 5)
        }
        let recorder = ImportRecorder()
        var finishedIDs: [String] = []
        let (controller, model) = try readyWithFake(assets: assets, fake: fake) { d in
            d.importer = recorder.handler()
        }
        let controllerFinish = model.onFinished
        model.onFinished = { id in
            finishedIDs.append(id)
            controllerFinish?(id)
        }
        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)

        let composeProbe = try probe("panorama.compose", in: host)
        XCTAssertTrue(pumpUntil(0.5) { composeProbe.label == "合成" })
        clickCenter(composeProbe, in: window)
        XCTAssertTrue(pumpUntil(2) { model.phase == .composing && fake.composeStarted })
        XCTAssertEqual(model.composeCallCount, 1)
        let segmented = try segmentedControl(in: host)
        XCTAssertFalse(segmented.isEnabled, "composing 时投影禁用")
        XCTAssertTrue(model.autoCrop)
        let checkbox = try probe("panorama.autoCrop", in: host)
        clickCheckbox(checkbox, in: window)
        XCTAssertTrue(model.autoCrop, "composing 时复选框禁用")
        host.layoutSubtreeIfNeeded(); pump(0.05)
        let composeDuring = try probe("panorama.compose", in: host)
        let cancelDuring = try probe("panorama.cancel", in: host)
        XCTAssertEqual(composeDuring.label, "合成中…")
        XCTAssertEqual(cancelDuring.label, "取消合成")
        clickCenter(composeDuring, in: window)
        XCTAssertEqual(model.composeCallCount, 1, "composing 时合成按钮禁用")

        let calls = fake.composeCalls
        XCTAssertEqual(calls.count, 1)
        let composeCall = try XCTUnwrap(calls.first)
        XCTAssertEqual(composeCall.projection, model.projection)
        XCTAssertEqual(composeCall.autoCrop, model.autoCrop)
        XCTAssertEqual(composeCall.url.lastPathComponent, "SHOT_0001-panorama.dng")
        XCTAssertTrue(composeCall.url.path.contains("/photons-panorama-"))
        let tempDir = composeCall.url.deletingLastPathComponent()

        composeGate.signal()
        XCTAssertTrue(pumpUntil(3) { finishedIDs == ["NEWID"] && controller.model == nil },
                      "合成入库后 onFinished 被调用并关窗")
        pump(0.1)
        XCTAssertEqual(controller.window?.isVisible, false, "窗口关闭")
        XCTAssertTrue(session.assets.contains { $0.id == "NEWID" }, "reload 后新 asset 出现")
        XCTAssertEqual(session.selection, ["NEWID"], "入库成功后选中新照片")
        let importCalls = recorder.calls
        XCTAssertEqual(importCalls.count, 1)
        XCTAssertEqual(importCalls.first?.assetID, assets[0].id)
        XCTAssertEqual(importCalls.first?.url.standardizedFileURL,
                       composeCall.url.standardizedFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.path),
                       "临时目录在 importer 完成后清理")
        print("⑧ compose=\(composeCall.url.lastPathComponent) projection=\(composeCall.projection.rawValue) "
              + "autoCrop=\(composeCall.autoCrop) selection=\(session.selection) tempCleaned=true")
    }

    // MARK: - ⑨ real end-to-end

    private enum WorldFixture {
        static let width = 360
        static let height = 240
        static let hfov = 50.0

        static func hash(_ x: Int, _ y: Int) -> Double {
            let a = UInt64(bitPattern: Int64(x &* 374761393 &+ y &* 668265263))
            var z = a &* 0x9E3779B97F4A7C15
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return Double((z ^ (z >> 31)) & 0xFFFFFF) / Double(0x1000000)
        }

        static func clamp(_ x: Double) -> Double {
            min(1.0, max(0.0, x))
        }

        static func color(lon: Double, lat: Double) -> (Double, Double, Double) {
            let a = sin(11.0 * lon + 7.0 * sin(5.0 * lat))
            let b = sin(29.0 * lon - 19.0 * lat + 1.3 * cos(9.0 * lat))
            let c = cos(53.0 * lon + 41.0 * lat)
            let cellX = Int(floor((lon + .pi) * 24.0))
            let cellY = Int(floor((lat + .pi / 2.0) * 16.0))
            let block = hash(cellX, cellY) - 0.5
            let base = 0.34 + 0.13 * a + 0.09 * b + 0.05 * c + 0.20 * block
            let r = clamp(base + 0.05 * sin(17.0 * lon - 13.0 * lat))
            let g = clamp(base)
            let bl = clamp(base + 0.06 * cos(23.0 * lon + 11.0 * lat))
            return (r, g, bl)
        }

        static func writeJPEG(to url: URL, yawDegrees: Double) throws {
            let w = width, h = height
            let f = Double(w) / 2.0 / tan(hfov * .pi / 360.0)
            let yaw = yawDegrees * .pi / 180.0
            let cy = cos(yaw), sy = sin(yaw)
            var rgba = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0 ..< h {
                let py = Double(y) + 0.5
                for x in 0 ..< w {
                    let px = Double(x) + 0.5
                    let dx = (px - Double(w) / 2.0) / f
                    let dy = (py - Double(h) / 2.0) / f
                    let len = (dx * dx + dy * dy + 1.0).squareRoot()
                    let rx = dx / len, ry = dy / len, rz = 1.0 / len
                    let wx = cy * rx + sy * rz
                    let wy = ry
                    let wz = -sy * rx + cy * rz
                    let lon = atan2(wx, wz)
                    let lat = asin(max(-1.0, min(1.0, wy)))
                    let (r, g, b) = color(lon: lon, lat: lat)
                    let i = (y * w + x) * 4
                    rgba[i] = UInt8((r * 255.0).rounded())
                    rgba[i + 1] = UInt8((g * 255.0).rounded())
                    rgba[i + 2] = UInt8((b * 255.0).rounded())
                    rgba[i + 3] = 255
                }
            }
            let data = Data(rgba)
            let provider = CGDataProvider(data: data as CFData)!
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                                bytesPerRow: w * 4, space: space,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: false,
                                intent: .defaultIntent)!
            guard let dest = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw NSError(domain: "fixture", code: 1)
            }
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: 0.92
            ]
            CGImageDestinationAddImage(dest, image, options as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                throw NSError(domain: "fixture", code: 2)
            }
        }
    }

    func testRealEndToEndComposeImportManifestAndSelection() throws {
        let assets = try makeSession(files: [
            ("PANO_0001.jpg", { url in try WorldFixture.writeJPEG(to: url, yawDegrees: 0) }),
            ("PANO_0002.jpg", { url in try WorldFixture.writeJPEG(to: url, yawDegrees: 22) })
        ])
        session.setSelection(Set(assets.map(\.id)), anchor: assets[0].id)
        let chosen = session.selectedAssets
        XCTAssertEqual(chosen.map(\.filename), ["PANO_0001.jpg", "PANO_0002.jpg"])
        let tempBefore = Set((try? FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory,
            includingPropertiesForKeys: nil))?.map(\.lastPathComponent)
            .filter { $0.hasPrefix("photons-panorama-") } ?? [])

        var d = PanoramaComposeDependencies()
        d.offscreenForTesting = true
        let controller = PanoramaWindowController()
        controllers.append(controller)
        let start = Date()
        controller.present(session: session, assets: chosen, dependencies: d)
        let model = try XCTUnwrap(controller.model)

        let readyDeadline = Date().addingTimeInterval(60)
        while Date() < readyDeadline {
            if model.phase == .ready { break }
            if case .failed(let msg) = model.phase {
                XCTFail("⑨ 真实分析失败：\(msg)")
                return
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(model.phase, .ready, "⑨ 60 s 内未 ready")
        let previewImage = try XCTUnwrap(model.previewImage, "⑨ previewImage 非空")
        let projectionAtCompose = model.projection
        let autoCropAtCompose = model.autoCrop
        XCTAssertTrue(autoCropAtCompose, "autoCrop 默认 true")
        let readySeconds = Date().timeIntervalSince(start)
        print(String(format: "⑨ ready %.2fs preview=%dx%d projection=%@ autoCrop=%@ status=%@",
                     readySeconds, previewImage.width, previewImage.height,
                     projectionAtCompose.rawValue, String(autoCropAtCompose), model.statusText))

        let countBefore = session.assets.count
        model.compose()
        let composeDeadline = Date().addingTimeInterval(120)
        var finished = false
        while Date() < composeDeadline {
            if controller.model == nil,
               session.assets.contains(where: { $0.ext == "dng" }) {
                finished = true
                break
            }
            if model.phase == .ready, let banner = model.errorBanner {
                XCTFail("⑨ 真实合成失败：\(banner)")
                return
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(finished, "⑨ 120 s 内未完成合成入库并关窗；phase=\(model.phase) "
                      + "banner=\(model.errorBanner ?? "nil")")
        let totalSeconds = Date().timeIntervalSince(start)

        let expectedFilename = "PANO_0001-panorama.dng"
        let newAsset = try XCTUnwrap(session.assets.first {
            $0.filename == expectedFilename && $0.ext == "dng"
        }, "⑨ 新 asset 名称 = \(expectedFilename)")
        XCTAssertEqual(session.assets.count, countBefore + 1)
        XCTAssertEqual(session.selection, [newAsset.id], "⑨ 入库后选中新照片")
        XCTAssertEqual(controller.window?.isVisible ?? false, false, "⑨ 窗口已关闭")
        XCTAssertNil(controller.model)

        let copyRoot = try XCTUnwrap(try catalog.root(id: newAsset.sourceRootId))
        XCTAssertEqual(copyRoot.managementMode, .copy, "⑨ sourceRootId 指向 copy root")
        let newFile = try catalog.fileURL(for: newAsset)
        XCTAssertTrue(newFile.path.hasPrefix(catalog.layout.originalsURL.path + "/"),
                      "⑨ 文件在 originals/ 下：\(newFile.path)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: newFile.path), "⑨ 文件存在")
        print("⑨ assetID=\(newAsset.id) filename=\(newAsset.filename) relPath=\(newAsset.relPath) "
              + "file=\(newFile.path)")

        let manifest = try RotationPanoramaDNG.manifest(from: newFile)
        XCTAssertEqual(manifest.projection, projectionAtCompose.rawValue,
                       "manifest projection == 点合成时的 projection")
        XCTAssertNoThrow(try manifest.validate())
        XCTAssertNotNil(manifest.crop, "autoCrop 默认 true 时 manifest.crop != nil")
        let sizeBytes = (try? FileManager.default.attributesOfItem(atPath: newFile.path)[.size] as? Int)
            .flatMap { $0 } ?? 0
        print(String(format: "⑨ DNG %.2fs total=%.2fs projection=%@ crop=%@ fileBytes=%d",
                     totalSeconds - readySeconds, totalSeconds,
                     manifest.projection, manifest.crop == nil ? "nil" : "present", sizeBytes))

        let tempAfter = Set((try? FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory,
            includingPropertiesForKeys: nil))?.map(\.lastPathComponent)
            .filter { $0.hasPrefix("photons-panorama-") } ?? [])
        XCTAssertTrue(tempAfter.subtracting(tempBefore).isEmpty,
                      "⑨ 临时 DNG 目录已清理：\(tempAfter.subtracting(tempBefore))")
    }

    // MARK: - ⑩ failure / duplicate / cancel

    func testComposeFailureAndDuplicateBannersKeepPreviewAndAllowRetry() throws {
        let assets = try makeTinySession(count: 3)
        let fake = FakePanoramaSession(defaultProjection: .cylindrical)
        fake.composeError = PanoramaFailure("x")
        let recorder = ImportRecorder()
        let (controller, model) = try readyWithFake(assets: assets, fake: fake) { d in
            d.importer = recorder.handler()
        }
        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let originalImage = try XCTUnwrap(model.previewImage)

        clickCenter(try probe("panorama.compose", in: host), in: window)
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.errorBanner != nil
        })
        XCTAssertEqual(model.errorBanner, "合成失败：x")
        XCTAssertEqual(model.phase, .ready)
        XCTAssertTrue(model.previewImage === originalImage, "失败后预览仍在")
        XCTAssertEqual(model.composeCallCount, 1)
        host.layoutSubtreeIfNeeded(); pump(0.05)
        let banner = try probe("panorama.banner", in: host)
        XCTAssertEqual(banner.label, "合成失败：x", "错误横幅渲染")
        let composeAgain = try probe("panorama.compose", in: host)
        XCTAssertEqual(composeAgain.label, "合成")

        fake.composeError = nil
        recorder.result = nil
        clickCenter(composeAgain, in: window)
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.composeCallCount == 2
                && model.errorBanner == "合成结果已经在库里（内容相同）"
        }, "importer 返回 nil 时显示已存在横幅；banner=\(model.errorBanner ?? "nil")")
        XCTAssertEqual(model.errorBanner, "合成结果已经在库里（内容相同）")
        XCTAssertEqual(model.phase, .ready)
        XCTAssertTrue(model.previewImage === originalImage)
        XCTAssertEqual(controller.window?.isVisible, true, "已存在时不关窗")
        XCTAssertNotNil(controller.model)
        print("⑩ failure banner=\(banner.label) · duplicate banner=\(model.errorBanner ?? "nil") "
              + "composeCalls=\(model.composeCallCount)")
    }

    func testCancelWhileComposingCancelsTokenWithoutImport() throws {
        let assets = try makeTinySession(count: 3)
        let fake = FakePanoramaSession(defaultProjection: .cylindrical)
        fake.composeHook = { cancellation, _ in
            while true {
                try cancellation.check()
                Thread.sleep(forTimeInterval: 0.003)
            }
        }
        let recorder = ImportRecorder()
        let (controller, model) = try readyWithFake(assets: assets, fake: fake) { d in
            d.importer = recorder.handler()
        }
        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        clickCenter(try probe("panorama.compose", in: host), in: window)
        XCTAssertTrue(pumpUntil(2) { model.phase == .composing && fake.composeStarted })
        let cancelProbe = try probe("panorama.cancel", in: host)
        XCTAssertEqual(cancelProbe.label, "取消合成")
        clickCenter(cancelProbe, in: window)
        XCTAssertTrue(pumpUntil(2) { controller.model == nil }, "取消后窗口关闭")
        XCTAssertEqual(controller.window?.isVisible, false)
        let token = try XCTUnwrap(fake.lastComposeCancellation)
        XCTAssertThrowsError(try token.check(), "PanoramaCancellation 被 cancel")
        XCTAssertTrue(pumpUntil(2) { fake.observedCancellation },
                      "fake compose checkpoint 抛 CancellationError")
        XCTAssertTrue(recorder.calls.isEmpty, "取消后不调用 importer")
        XCTAssertEqual(model.composeCallCount, 1)
        pump(0.1)
        let cancelledTempDir = fake.composeCalls.first?.url.deletingLastPathComponent().path ?? ""
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledTempDir),
                       "取消后临时目录清理")
        print("⑩ composing cancel: token cancelled, importerCalls=0, window closed")
    }

    func testClosingWindowDuringAnalysisCancelsAndClearsController() throws {
        let assets = try makeTinySession(count: 3)
        let factory = FakeSessionFactory(session: FakePanoramaSession())
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        factory.gate = gate
        let d = deps(factory: factory)
        let (controller, model) = try present(assets, dependencies: d)
        XCTAssertTrue(pumpUntil(2) { factory.callCount == 1 })
        let token = try XCTUnwrap(factory.lastToken)
        XCTAssertEqual(model.phase, .analyzing)
        controller.window?.close()
        XCTAssertTrue(pumpUntil(2) { controller.model == nil },
                      "windowWillClose 清空 model")
        XCTAssertTrue(controller.presentedAssets.isEmpty)
        XCTAssertEqual(controller.window?.isVisible, false)
        XCTAssertThrowsError(try token.check(), "关闭窗口取消 token")
        XCTAssertTrue(pumpUntil(2) { factory.factoryExited },
                      "分析线程看到取消并退出")
        XCTAssertEqual(model.phase, .analyzing, "已关闭的 model 不残留回调")
        print("⑩ analyzing close: token cancelled, controller cleared, window closed")
    }

    // MARK: - ⑪ reuse

    func testWindowReuseSameSelectionReplacementAndOpenReuse() throws {
        let assets = try makeTinySession(count: 4)
        let first = Array(assets.prefix(2))
        let second = Array(assets.suffix(2))
        let fake = FakePanoramaSession(defaultProjection: .cylindrical)
        let factory = FakeSessionFactory(session: fake)
        let d = deps(factory: factory)
        let (controller, model) = try present(first, dependencies: d)
        XCTAssertTrue(pumpUntil(3) { model.phase == .ready })
        let window1 = try XCTUnwrap(controller.window)
        let callsBefore = fake.renderCalls.count

        controller.present(session: session, assets: first, dependencies: d)
        XCTAssertTrue(controller.window === window1, "同选择复用同一 window")
        XCTAssertTrue(controller.model === model, "同选择不重建 model")
        XCTAssertEqual(fake.renderCalls.count, callsBefore, "同选择不重算")
        XCTAssertEqual(controller.presentedAssets.map(\.id), first.map(\.id))

        // open with the same selection also reuses (not closing/rebuilding).
        controller.open(session: session, assets: first)
        XCTAssertTrue(controller.window === window1)
        XCTAssertTrue(controller.model === model)
        XCTAssertEqual(fake.renderCalls.count, callsBefore)

        // Different assets: old window closes, old model is cancelled, new window/model appear.
        controller.present(session: session, assets: second, dependencies: d)
        XCTAssertFalse(controller.window === window1, "不同选择建新窗")
        let model2 = try XCTUnwrap(controller.model)
        XCTAssertFalse(model2 === model, "不同选择建新 model")
        XCTAssertEqual(controller.presentedAssets.map(\.id), second.map(\.id))
        XCTAssertEqual(window1.isVisible, false, "旧窗关闭")
        let oldRenderCount = model.renderCallCount
        let oldProjection = model.projection
        model.selectProjection(oldProjection == .perspective ? .spherical : .perspective)
        XCTAssertEqual(model.renderCallCount, oldRenderCount, "旧 model 已作废")
        let window2 = try XCTUnwrap(controller.window)
        XCTAssertNotNil(window2)
        XCTAssertTrue(pumpUntil(3) { model2.phase == .ready })
        print("⑪ reuse same window=\(window1 === controller.window ? "new" : "old?") "
              + "oldClosed=\(!window1.isVisible) newReady=\(model2.phase)")
    }

    func testSharedOpenSameSelectionDoesNotRebuild() throws {
        let assets = try makeTinySession(count: 3)
        session.setSelection(Set(assets.map(\.id)), anchor: assets[0].id)
        let chosen = session.selectedAssets
        let shared = PanoramaWindowController.shared
        defer {
            shared.model?.windowDidClose()
            shared.window?.orderOut(nil)
            shared.window?.close()
            pump(0.2)
        }
        shared.open(session: session, assets: chosen)
        let window1 = try XCTUnwrap(shared.window)
        let model1 = try XCTUnwrap(shared.model)
        XCTAssertEqual(shared.presentedAssets.map(\.id), chosen.map(\.id))
        pump(0.15)
        shared.open(session: session, assets: chosen)
        XCTAssertTrue(shared.window === window1, "shared.open 同选择复用窗口")
        XCTAssertTrue(shared.model === model1, "shared.open 同选择不重建 model")
        print("⑪ shared.open same selection reused window/model")
    }
}
