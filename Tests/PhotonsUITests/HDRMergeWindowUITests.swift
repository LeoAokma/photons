import XCTest
import AppKit
import SwiftUI
import CoreGraphics
import GRDB
import PhotonsCatalog
import PhotonsCore
import PhotonsLocalization
import PhotonsPanorama
import PhotonsHDRMerge
@testable import PhotonsUI

/// 798 — window acceptance: real NSWindow presentation, analyzing → ready state machine, deghost
/// switching and stale render discard, compose via the existing session merge path (captured
/// assets, success auto-close, failure banner/retry, cancel while composing), close cancels the
/// preview token, reuse/replacement, and a real end-to-end preview from the committed bracket pair.
@MainActor
final class HDRMergeWindowUITests: XCTestCase {

    private var workDir: URL!
    private var src: URL!
    private var packageURL: URL!
    private var catalog: Catalog!
    private var session: CatalogSession!
    private var root: SourceRoot!
    private var controllers: [HDRMergeWindowController] = []
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-hdr798-win-\(UUID().uuidString)", isDirectory: true)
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
        pump(0.1)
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

    private static func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // PhotonsUITests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // package root
            .appendingPathComponent("Tests/Fixtures/\(name)")
    }

    private static var smallRGGB: URL { fixture("small-rggb.dng") }

    @discardableResult
    private func makeSession(dng: Int = 3, jpeg: Int = 0,
                             useFixtureContents: Bool = false) throws -> [Asset] {
        packageURL = workDir.appendingPathComponent("S798.\(LibraryLayout.packageExtension)", isDirectory: true)
        let setup = try Catalog.create(at: packageURL)
        catalog = setup
        root = try setup.ensureRoot(for: src, mode: .reference)

        var assets: [Asset] = []
        for i in 0 ..< dng + jpeg {
            let isRaw = i < dng
            let name = String(format: isRaw ? "IMG_%04d.dng" : "IMG_%04d.jpg", i)
            let url = src.appendingPathComponent(name)
            if isRaw && useFixtureContents {
                try FileManager.default.copyItem(at: Self.smallRGGB, to: url)
            } else {
                try Data([0x00]).write(to: url)
            }
            let asset = Asset(sourceRootId: root.id, relPath: name, filename: name,
                              ext: isRaw ? "dng" : "jpg",
                              kind: isRaw ? .raw : .jpeg, size: 1, mtime: 0,
                              contentHash: UUID().uuidString,
                              width: 6000, height: 4000,
                              captureTime: String(format: "2026-01-01T10:%02d:00Z", i),
                              captureLocalDate: "2026-01-01 10:00",
                              cameraModel: "LEICA SL3", cameraKey: "leica|sl3")
            try setup.dbQueue.write { db in try asset.insert(db) }
            assets.append(asset)
        }

        let store = MemoryStore()
        let s = CatalogSession(filterStore: store, sortPreferenceStore: store,
                               remembersRecentLibrary: false)
        try s.open(packageURL)
        s.setSortOrder(.newestFirst)
        session = s
        return assets
    }

    /// Copies the committed bracket pair into a reference root (same shape as the menu suite's ⑧).
    private func makeRealBracketSession() throws -> [Asset] {
        _ = try makeSession(dng: 0, jpeg: 0)
        let dir = workDir.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("FRAME_A.dng")
        let b = dir.appendingPathComponent("FRAME_B.dng")
        try FileManager.default.copyItem(at: Self.fixture("hdr-bracket-a.dng"), to: a)
        try FileManager.default.copyItem(at: Self.fixture("hdr-bracket-b.dng"), to: b)
        let realRoot = try catalog.ensureRoot(for: dir, mode: .reference)
        var frames: [Asset] = []
        for (i, url) in [a, b].enumerated() {
            let asset = Asset(sourceRootId: realRoot.id, relPath: url.lastPathComponent,
                              filename: url.lastPathComponent, ext: "dng", kind: .raw,
                              size: 1, mtime: 0, contentHash: UUID().uuidString,
                              width: 2094, height: 1774,
                              captureTime: String(format: "2026-04-01T08:%02d:00Z", i),
                              captureLocalDate: "2026-04-01")
            try catalog.dbQueue.write { db in try asset.insert(db) }
            frames.append(asset)
        }
        session.reload()
        return frames
    }

    // MARK: - fake session / factory

    private final class FakeHDRPreviewSession: HDRMergePreviewSessionProtocol {
        private let lock = NSLock()
        private var _renderCalls: [HDRMergeDeghost] = []
        private var _tokens: [PanoramaCancellation] = []
        private var renderHookStore: ((HDRMergeDeghost, Int) -> Void)?
        private var renderErrorStore: Error?
        private var defaultGhostFraction: Double
        private var ghostFractions: [HDRMergeDeghost: Double] = [:]
        let renderWidth: Int
        let renderHeight: Int

        init(defaultGhostFraction: Double = 0.025,
             renderWidth: Int = 64, renderHeight: Int = 48) {
            self.defaultGhostFraction = defaultGhostFraction
            self.renderWidth = renderWidth
            self.renderHeight = renderHeight
        }

        var renderCalls: [HDRMergeDeghost] {
            lock.lock(); defer { lock.unlock() }
            return _renderCalls
        }

        var lastToken: PanoramaCancellation? {
            lock.lock(); defer { lock.unlock() }
            return _tokens.last
        }

        func setRenderHook(_ hook: ((HDRMergeDeghost, Int) -> Void)?) {
            lock.lock(); renderHookStore = hook; lock.unlock()
        }

        func setRenderError(_ error: Error?) {
            lock.lock(); renderErrorStore = error; lock.unlock()
        }

        func setGhostFraction(_ fraction: Double, for level: HDRMergeDeghost) {
            lock.lock(); ghostFractions[level] = fraction; lock.unlock()
        }

        func render(deghost: HDRMergeDeghost, cancellation: PanoramaCancellation,
                    progress: @escaping (String) -> Void) throws -> HDRMergePreviewResult {
            try cancellation.check()
            lock.lock()
            _renderCalls.append(deghost)
            let callIndex = _renderCalls.count
            _tokens.append(cancellation)
            let hook = renderHookStore
            let error = renderErrorStore
            let fraction = ghostFractions[deghost] ?? defaultGhostFraction
            let w = renderWidth
            let h = renderHeight
            lock.unlock()

            if let hook { hook(deghost, callIndex) }
            try cancellation.check()
            if let error { throw error }
            let fill = UInt8(((HDRMergeWindowView.deghostLevels.firstIndex(of: deghost) ?? 0) * 35) &+ 50)
            let image = Self.makeImage(width: w, height: h, fill: fill)
            return HDRMergePreviewResult(image: image, width: w, height: h,
                                         ghostFraction: fraction, deghost: deghost)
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

    private final class FakeHDRPreviewSessionFactory {
        private let lock = NSLock()
        private var _session: HDRMergePreviewSessionProtocol?
        private var _error: Error?
        private var _calls = 0
        private var _urls: [[URL]] = []
        private var _edges: [Int] = []
        private var _tokens: [PanoramaCancellation] = []
        private var _progress: ((String) -> Void)?
        private var _factoryExited = false

        var gate: DispatchSemaphore?
        var progressLinesOnCall: [String] = []

        init(session: HDRMergePreviewSessionProtocol? = nil, error: Error? = nil) {
            _session = session
            _error = error
        }

        var callCount: Int { lock.lock(); defer { lock.unlock() }; return _calls }
        var urlsSeen: [[URL]] { lock.lock(); defer { lock.unlock() }; return _urls }
        var edgesSeen: [Int] { lock.lock(); defer { lock.unlock() }; return _edges }
        var lastToken: PanoramaCancellation? {
            lock.lock(); defer { lock.unlock() }; return _tokens.last
        }
        var factoryExited: Bool { lock.lock(); defer { lock.unlock() }; return _factoryExited }

        func emitProgress(_ line: String) {
            lock.lock()
            let closure = _progress
            lock.unlock()
            closure?(line)
        }

        private func waitGate(_ gate: DispatchSemaphore,
                              cancellation: PanoramaCancellation) throws {
            while gate.wait(timeout: .now() + 0.01) == .timedOut {
                try cancellation.check()
            }
        }

        func make() -> HDRMergePreviewSessionFactory {
            { urls, edge, cancellation, progress in
                self.lock.lock()
                self._calls += 1
                self._urls.append(urls)
                self._edges.append(edge)
                self._tokens.append(cancellation)
                self._progress = progress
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
                guard let session else {
                    throw HDRMergePipelineError.failed("no fake session")
                }
                return session
            }
        }
    }

    private final class MergeRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _levels: [HDRMergeDeghost] = []
        private var _frameCounts: [Int] = []
        func record(_ deghost: HDRMergeDeghost, frames: Int) {
            lock.lock()
            _levels.append(deghost)
            _frameCounts.append(frames)
            lock.unlock()
        }
        var levels: [HDRMergeDeghost] {
            lock.lock(); defer { lock.unlock() }; return _levels
        }
        var frameCounts: [Int] {
            lock.lock(); defer { lock.unlock() }; return _frameCounts
        }
    }

    private func makeOverride(outputName: String, marker: UInt8,
                              recorder: MergeRecorder,
                              gate: DispatchSemaphore? = nil) -> @Sendable ([URL], URL?, HDRMergeDeghost, HDRMergeService.ProgressHandler?, ((URL) -> Void)?) throws -> HDRMergeService.Outcome {
        let fixture = Self.smallRGGB
        return { frames, outputDirectory, deghost, progress, _ in
            recorder.record(deghost, frames: frames.count)
            progress?("解码 1/\(frames.count)…")
            if let gate { gate.wait() }
            let dir = outputDirectory ?? frames[0].deletingLastPathComponent()
            let out = dir.appendingPathComponent(outputName)
            var data = try Data(contentsOf: fixture)
            data.append(marker)
            try data.write(to: out)
            return HDRMergeService.Outcome(output: out, width: 1024, height: 1024,
                                           bytes: data.count, frameCount: frames.count,
                                           whiteLevel: 65535, metadataFrom: frames[0],
                                           reference: frames.last ?? frames[0],
                                           exposureEV: Array(repeating: 0, count: frames.count),
                                           report: ["override"])
        }
    }

    // MARK: - hosting helpers

    private func presentViaFactory(_ assets: [Asset],
                                   factory: FakeHDRPreviewSessionFactory,
                                   queue: DispatchQueue? = nil,
                                   configure: ((inout HDRMergeWindowDependencies) -> Void)? = nil)
        throws -> (HDRMergeWindowController, HDRMergeWindowModel) {
        var d = HDRMergeWindowDependencies()
        d.offscreenForTesting = true
        d.sessionFactory = factory.make()
        if let queue { d.queue = queue }
        configure?(&d)
        let controller = HDRMergeWindowController()
        controllers.append(controller)
        controller.present(session: session, assets: assets, dependencies: d)
        let model = try XCTUnwrap(controller.model)
        return (controller, model)
    }

    private func present(_ assets: [Asset], fake: FakeHDRPreviewSession,
                         queue: DispatchQueue? = nil,
                         configure: ((inout HDRMergeWindowDependencies) -> Void)? = nil)
        throws -> (HDRMergeWindowController, HDRMergeWindowModel) {
        let factory = FakeHDRPreviewSessionFactory(session: fake)
        return try presentViaFactory(assets, factory: factory, queue: queue, configure: configure)
    }

    private func readyWithFake(assets: [Asset], fake: FakeHDRPreviewSession,
                               queue: DispatchQueue? = nil,
                               configure: ((inout HDRMergeWindowDependencies) -> Void)? = nil)
        throws -> (HDRMergeWindowController, HDRMergeWindowModel) {
        let (controller, model) = try present(assets, fake: fake, queue: queue, configure: configure)
        XCTAssertTrue(pumpUntil(3) { model.phase == .ready }, "fake session never became ready")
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
        let labels = HDRMergeWindowView.deghostTitles
        let controls = allViews(in: root).compactMap { $0 as? NSSegmentedControl }
        let match = controls.first { control in
            (0 ..< control.segmentCount).compactMap { control.label(forSegment: $0) } == labels
        }
        return try XCTUnwrap(match, "no deghost segmented control; labels="
            + controls.map { c in
                (0 ..< c.segmentCount).compactMap { c.label(forSegment: $0) }.joined(separator: "/")
            }.joined(separator: ","))
    }

    private func hostView(_ controller: HDRMergeWindowController) throws -> NSView {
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

    private func rowCount() throws -> Int {
        try catalog.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assets") ?? -1
        }
    }

    // MARK: - ① presentation & layout

    func testWindowPresentationFrameSizingAndLayout() throws {
        let assets = try makeSession(dng: 3)
        let fake = FakeHDRPreviewSession()
        let (controller, model) = try readyWithFake(assets: assets, fake: fake)

        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.title, "HDR 合成")
        XCTAssertEqual(window.minSize, NSSize(width: 720, height: 520))
        let hosting = try XCTUnwrap(window.contentViewController as? NSHostingController<HDRMergeWindowView>)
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
        XCTAssertEqual(model.phase, .ready)
        print("① frame=\(window.frame) contentRect=\(window.contentRect(forFrameRect: window.frame))")

        let host = try hostView(controller)
        for id in ["hdrmerge.stage", "hdrmerge.preview", "hdrmerge.deghost", "hdrmerge.legend",
                   "hdrmerge.status", "hdrmerge.compose", "hdrmerge.cancel"] {
            let probe = try self.probe(id, in: host)
            let rect = probe.convert(probe.bounds, to: host)
            print("① \(id) rect=\(rect)")
            XCTAssertGreaterThan(rect.width, 0, "\(id) 宽度")
            XCTAssertGreaterThan(rect.height, 0, "\(id) 高度")
            XCTAssertTrue(host.bounds.insetBy(dx: -1, dy: -1).contains(rect),
                          "① \(id) frame \(rect) 必须在 content 可见区域 \(host.bounds) 内")
        }
        let stage = try probe("hdrmerge.stage", in: host)
        XCTAssertGreaterThan(stage.convert(stage.bounds, to: host).height, 200,
                             "预览舞台占据剩余高度")
        let segmented = try segmentedControl(in: host)
        XCTAssertEqual(segmented.segmentCount, 4)
        XCTAssertEqual((0 ..< segmented.segmentCount).compactMap { segmented.label(forSegment: $0) },
                       HDRMergeWindowView.deghostTitles)
        XCTAssertEqual(segmented.selectedSegment, 2, "默认去鬼影：中")
        XCTAssertEqual(try probe("hdrmerge.legend", in: host).label, "红色：检测到的鬼影")
        XCTAssertEqual(try probe("hdrmerge.compose", in: host).label, "合成")
        XCTAssertEqual(try probe("hdrmerge.cancel", in: host).label, "取消")
    }

    // MARK: - ② analyzing → ready

    func testInitialAnalyzingProgressMappingAndReadyState() throws {
        let assets = try makeSession(dng: 3)
        let fake = FakeHDRPreviewSession(defaultGhostFraction: 0.025)
        let factory = FakeHDRPreviewSessionFactory(session: fake)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        factory.gate = gate
        let (controller, model) = try presentViaFactory(assets, factory: factory)

        XCTAssertEqual(model.phase, .analyzing, "present 后立即是 analyzing")
        XCTAssertEqual(model.progressText, "正在分析照片…")
        XCTAssertEqual(controller.model === model, true)
        XCTAssertEqual(controller.window?.isVisible, true)
        let host = try hostView(controller)
        XCTAssertEqual(try probe("hdrmerge.status", in: host).label, "正在分析照片…")

        XCTAssertTrue(pumpUntil(2) { factory.callCount == 1 })
        XCTAssertEqual(factory.urlsSeen.first?.map(\.lastPathComponent), assets.map(\.filename))
        XCTAssertEqual(factory.edgesSeen, [1024])
        factory.emitProgress("解码 1/3…")
        XCTAssertTrue(pumpUntil(1) { model.progressText == "正在分析照片 1/3…" })
        host.layoutSubtreeIfNeeded(); pump(0.05)
        XCTAssertEqual(try probe("hdrmerge.status", in: host).label, "正在分析照片 1/3…")

        gate.signal()
        XCTAssertTrue(pumpUntil(3) { model.phase == .ready })
        XCTAssertEqual(fake.renderCalls, [.medium])
        XCTAssertEqual(model.deghost, .medium)
        XCTAssertEqual(model.renderCallCount, 1)
        XCTAssertEqual(model.previewWidth, 64)
        XCTAssertEqual(model.previewHeight, 48)
        XCTAssertEqual(model.ghostFraction, 0.025, accuracy: 1e-9)
        XCTAssertNotNil(model.previewImage)
        XCTAssertEqual(model.statusText, "预览 64 × 48，鬼影占 2.5%")
        XCTAssertEqual(model.progressText, "")
        XCTAssertNil(model.errorBanner)
        host.layoutSubtreeIfNeeded(); pump(0.05)
        XCTAssertEqual(try probe("hdrmerge.status", in: host).label, model.statusText)
        print("② ready status=\(model.statusText) edges=\(factory.edgesSeen)")
    }

    // MARK: - ③ analysis failure

    func testAnalysisFailureShowsStageMessageAndDisablesControls() throws {
        let assets = try makeSession(dng: 3)
        let expected = HDRMergePipelineError.unreadable("x").description
        let factory = FakeHDRPreviewSessionFactory(error: HDRMergePipelineError.unreadable("x"))
        let (controller, model) = try presentViaFactory(assets, factory: factory)
        XCTAssertTrue(pumpUntil(3) {
            if case .failed = model.phase { return true }
            return false
        })
        XCTAssertEqual(model.phase, .failed(expected))
        XCTAssertTrue(expected.contains("x"), "失败文案包含原因：\(expected)")
        XCTAssertNil(model.previewImage)
        XCTAssertEqual(model.progressText, "")

        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let failedProbe = try probe("hdrmerge.failed", in: host)
        XCTAssertEqual(failedProbe.label, "无法合成 HDR")
        XCTAssertGreaterThan(failedProbe.bounds.width, 0)
        let segmented = try segmentedControl(in: host)
        XCTAssertFalse(segmented.isEnabled, "failed 时去鬼影选择器禁用")
        let composeProbe = try probe("hdrmerge.compose", in: host)
        clickCenter(composeProbe, in: window)
        XCTAssertEqual(model.composeCallCount, 0, "failed 时合成按钮禁用")
        XCTAssertEqual(model.phase, .failed(expected))
        print("③ failed message=\(expected)")
    }

    // MARK: - ④ render failure & rollback

    func testPreviewRenderFailureRollsBackAndFirstFrameFailureFails() throws {
        let assets = try makeSession(dng: 3)
        let fake = FakeHDRPreviewSession()
        let (controller, model) = try readyWithFake(assets: assets, fake: fake)
        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let control = try segmentedControl(in: host)
        let originalImage = try XCTUnwrap(model.previewImage)
        let originalStatus = model.statusText

        fake.setRenderError(HDRMergePipelineError.failed("preview boom"))
        selectSegment(3, in: control)
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.errorBanner != nil
        })
        XCTAssertEqual(model.errorBanner, "预览失败：preview boom")
        XCTAssertEqual(model.deghost, .medium, "失败后回滚到 lastGood 档位")
        XCTAssertTrue(model.previewImage === originalImage, "失败后保留最后一次成功的预览")
        XCTAssertEqual(model.statusText, originalStatus)
        XCTAssertEqual(model.progressText, "")
        host.layoutSubtreeIfNeeded(); pump(0.05)
        XCTAssertEqual(try probe("hdrmerge.banner", in: host).label, "预览失败：preview boom")

        fake.setRenderError(nil)
        selectSegment(3, in: control)
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.renderCallCount == 3 && model.errorBanner == nil
        })
        XCTAssertEqual(model.deghost, .high)
        XCTAssertFalse(model.previewImage === originalImage)

        // First render failing (no preview yet) goes straight to .failed.
        let failing = FakeHDRPreviewSession()
        failing.setRenderError(HDRMergePipelineError.failed("first frame failed"))
        let (_, failedModel) = try present(assets, fake: failing)
        XCTAssertTrue(pumpUntil(3) {
            if case .failed = failedModel.phase { return true }
            return false
        })
        XCTAssertEqual(failedModel.phase, .failed("first frame failed"))
        XCTAssertNil(failedModel.previewImage)
        XCTAssertEqual(failedModel.progressText, "")
    }

    // MARK: - ⑤ deghost switching, replay and stale result

    func testDeghostSwitchReplayAndStaleRenderIsDiscarded() throws {
        let assets = try makeSession(dng: 3)
        let fake = FakeHDRPreviewSession()
        fake.setGhostFraction(0.123, for: .low)
        fake.setGhostFraction(0.789, for: .high)
        let concurrent = DispatchQueue(label: "photons.hdrmerge.ui.stale-test",
                                       qos: .userInitiated, attributes: .concurrent)
        let (controller, model) = try readyWithFake(assets: assets, fake: fake, queue: concurrent)
        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let control = try segmentedControl(in: host)
        XCTAssertEqual(control.selectedSegment, 2)
        XCTAssertEqual(fake.renderCalls, [.medium])

        selectSegment(0, in: control)
        XCTAssertTrue(pumpUntil(3) { model.phase == .ready && model.renderCallCount == 2 })
        XCTAssertEqual(model.deghost, .none)
        XCTAssertEqual(fake.renderCalls.last, HDRMergeDeghost.none)
        XCTAssertEqual(model.statusText, "预览 64 × 48，未去鬼影")
        let callsAfterNone = model.renderCallCount
        selectSegment(0, in: control)
        pump(0.2)
        XCTAssertEqual(model.renderCallCount, callsAfterNone, "重选当前档不发新 render")
        XCTAssertEqual(fake.renderCalls.count, 2)

        selectSegment(1, in: control)
        XCTAssertTrue(pumpUntil(3) { model.phase == .ready && model.renderCallCount == 3 })
        XCTAssertEqual(model.deghost, .low)
        XCTAssertEqual(model.statusText, "预览 64 × 48，鬼影占 12.3%")

        selectSegment(2, in: control)
        XCTAssertTrue(pumpUntil(3) { model.phase == .ready && model.renderCallCount == 4 })
        XCTAssertEqual(model.deghost, .medium)
        XCTAssertEqual(model.statusText, "预览 64 × 48，鬼影占 2.5%")

        selectSegment(3, in: control)
        XCTAssertTrue(pumpUntil(3) { model.phase == .ready && model.renderCallCount == 5 })
        XCTAssertEqual(model.deghost, .high)
        XCTAssertEqual(model.statusText, "预览 64 × 48，鬼影占 78.9%")
        XCTAssertEqual(fake.renderCalls, [.medium, .none, .low, .medium, .high])

        // Stale result: low render blocks, high finishes first, releasing low must be dropped.
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let blockedCallIndex = fake.renderCalls.count + 1
        fake.setGhostFraction(0.444, for: .low)
        fake.setRenderHook { deghost, callIndex in
            if deghost == .low && callIndex == blockedCallIndex {
                _ = gate.wait(timeout: .now() + 5)
            }
        }
        selectSegment(1, in: control)
        XCTAssertTrue(pumpUntil(2) {
            fake.renderCalls.count == 6 && model.phase == .rendering
        })
        XCTAssertEqual(model.deghost, .low)
        XCTAssertEqual(model.renderCallCount, 6)
        selectSegment(3, in: control)
        XCTAssertTrue(pumpUntil(3) {
            model.phase == .ready && model.deghost == .high && model.renderCallCount == 7
        })
        let highImage = try XCTUnwrap(model.previewImage)
        let highStatus = model.statusText
        XCTAssertEqual(model.ghostFraction, 0.789, accuracy: 1e-9)
        XCTAssertEqual(highStatus, "预览 64 × 48，鬼影占 78.9%")

        gate.signal()
        pump(0.4)
        XCTAssertEqual(model.deghost, .high)
        XCTAssertEqual(model.phase, .ready)
        XCTAssertTrue(model.previewImage === highImage, "旧请求的结果不得覆盖最新选择")
        XCTAssertEqual(model.statusText, highStatus)
        XCTAssertEqual(model.ghostFraction, 0.789, accuracy: 1e-9)
        XCTAssertEqual(fake.renderCalls.count, 7)
        print("⑤ renderCalls=\(fake.renderCalls.map(\.rawValue)) finalStatus=\(model.statusText)")
    }

    // MARK: - ⑥ compose success uses captured assets and closes the window

    func testComposeClickUsesCapturedAssetsStacksResultAndClosesWindow() throws {
        let assets = try makeSession(dng: 3, jpeg: 0, useFixtureContents: true)
        let beforeRows = try rowCount()
        let fake = FakeHDRPreviewSession()
        let (controller, model) = try readyWithFake(assets: assets, fake: fake)
        let recorder = MergeRecorder()
        let service = HDRMergeService()
        service.mergeOverride = makeOverride(outputName: "window-merged.dng", marker: 0x41,
                                             recorder: recorder)
        session.hdrMergeService = service

        // Change the live selection after the window captured its 3 assets.
        session.selectOnly(assets[0].id)
        pump(0.05)
        XCTAssertEqual(session.selectedAssets.count, 1)

        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let composeProbe = try probe("hdrmerge.compose", in: host)
        let beforeCompletion = session.hdrMergeCompletionCount
        let beforeTasks = session.backgroundTasks.tasks.count
        clickCenter(composeProbe, in: window)
        XCTAssertTrue(pumpUntil(10) { controller.model == nil }, "合成成功后窗口自动关闭")
        pump(0.1)

        XCTAssertNil(controller.model)
        XCTAssertTrue(controller.presentedAssets.isEmpty)
        XCTAssertEqual(controller.window?.isVisible, false, "窗口关闭")
        XCTAssertEqual(model.composeCallCount, 1)
        XCTAssertEqual(recorder.levels, [.medium])
        XCTAssertEqual(recorder.frameCounts, [3], "合成必须使用窗口捕获的 3 张，而非当前 1 张选择")
        XCTAssertNil(session.lastHDRMergeError)
        let report = try XCTUnwrap(session.lastHDRMergeReport)
        XCTAssertEqual(report.deghost, .medium)
        XCTAssertEqual(session.hdrMergeDeghost, .medium)
        XCTAssertEqual(report.frameCount, 3)
        XCTAssertEqual(try rowCount(), beforeRows + 1)
        XCTAssertTrue(session.assets.contains { $0.id == report.assetID })
        let stack = try XCTUnwrap(session.stacksByTopID[report.stackTopID])
        XCTAssertEqual(stack.topID, report.assetID)
        XCTAssertEqual(stack.count, 4)
        XCTAssertTrue(Set(assets.map(\.id)).isSubset(of: Set(stack.memberIDs)))
        XCTAssertEqual(session.selection, [report.assetID])
        XCTAssertEqual(session.hdrMergeCompletionCount, beforeCompletion + 1)
        XCTAssertEqual(session.backgroundTasks.tasks.count, beforeTasks + 1)
        let task = try XCTUnwrap(session.backgroundTasks.tasks.last)
        XCTAssertEqual(task.kind, .hdrMerge)
        XCTAssertEqual(task.total, 3)
        XCTAssertEqual(task.state, .finished)
        XCTAssertEqual(task.completed, task.total)
        print("⑥ report deghost=\(report.deghost.rawValue) frames=\(report.frameCount) "
              + "stackCount=\(stack.count) task=\(task.state.rawValue)")
    }

    // MARK: - ⑦ compose failure, banner and retry

    func testComposeFailureShowsBannerAndAllowsRetry() throws {
        let assets = try makeSession(dng: 3, jpeg: 0, useFixtureContents: true)
        let fake = FakeHDRPreviewSession()
        let (controller, model) = try readyWithFake(assets: assets, fake: fake)
        let recorder = MergeRecorder()
        let service = HDRMergeService()
        service.mergeOverride = { _, _, _, _, _ in
            throw HDRMergeService.Failure.incompatibleFrames("boom")
        }
        session.hdrMergeService = service

        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let baseline = session.hdrMergeCompletionCount
        clickCenter(try probe("hdrmerge.compose", in: host), in: window)
        XCTAssertTrue(pumpUntil(5) {
            model.phase == .ready && model.errorBanner != nil
                && session.hdrMergeCompletionCount > baseline
        })
        let expected = HDRMergeService.Failure.incompatibleFrames("boom").description
        XCTAssertEqual(model.errorBanner, expected)
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.composeProgress, "")
        XCTAssertEqual(model.composeCallCount, 1)
        XCTAssertNotNil(controller.model, "失败时窗口不关")
        XCTAssertEqual(controller.window?.isVisible, true)
        host.layoutSubtreeIfNeeded(); pump(0.05)
        XCTAssertEqual(try probe("hdrmerge.banner", in: host).label, expected)
        print("⑦ failure banner=\(expected)")

        service.mergeOverride = makeOverride(outputName: "window-retry.dng", marker: 0x42,
                                             recorder: recorder)
        let composeAgain = try probe("hdrmerge.compose", in: host)
        XCTAssertEqual(composeAgain.label, "合成")
        clickCenter(composeAgain, in: window)
        XCTAssertTrue(pumpUntil(10) { controller.model == nil }, "重试成功后窗口关闭")
        pump(0.1)
        XCTAssertNil(session.lastHDRMergeError)
        let report = try XCTUnwrap(session.lastHDRMergeReport)
        XCTAssertEqual(recorder.levels, [.medium])
        XCTAssertEqual(report.deghost, .medium)
        XCTAssertEqual(controller.window?.isVisible, false)
    }

    // MARK: - ⑧ cancel while composing only closes the window

    func testCancelWhileComposingClosesWindowButBackgroundMergeStillFinishes() throws {
        let assets = try makeSession(dng: 3, jpeg: 0, useFixtureContents: true)
        let beforeRows = try rowCount()
        let fake = FakeHDRPreviewSession()
        let (controller, model) = try readyWithFake(assets: assets, fake: fake)
        let recorder = MergeRecorder()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let service = HDRMergeService()
        service.mergeOverride = makeOverride(outputName: "window-cancelled-merged.dng", marker: 0x43,
                                             recorder: recorder, gate: gate)
        session.hdrMergeService = service
        let baseline = session.hdrMergeCompletionCount

        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        clickCenter(try probe("hdrmerge.compose", in: host), in: window)
        XCTAssertTrue(pumpUntil(3) { model.phase == .composing })
        XCTAssertTrue(pumpUntil(3) { recorder.levels == [.medium] })
        XCTAssertEqual(model.composeCallCount, 1)
        host.layoutSubtreeIfNeeded(); pump(0.05)
        let status = try probe("hdrmerge.status", in: host)
        XCTAssertTrue(status.label == "准备合成…" || status.label.hasPrefix("解码"),
                      "状态行显示准备合成/进度：\(status.label)")

        let cancelProbe = try probe("hdrmerge.cancel", in: host)
        XCTAssertEqual(cancelProbe.label, "取消", "合成中取消按钮标题仍是「取消」")
        clickCenter(cancelProbe, in: window)
        XCTAssertTrue(pumpUntil(2) { controller.model == nil }, "取消后窗口关闭")
        XCTAssertEqual(controller.window?.isVisible, false)
        XCTAssertEqual(model.composeProgress, "")
        XCTAssertTrue(session.isHDRMergeRunning, "取消只是关窗，不中止后台合成")

        gate.signal()
        XCTAssertTrue(pumpUntil(10) { session.hdrMergeCompletionCount > baseline },
                      "放行后 session 的合成仍应完成")
        pump(0.1)
        XCTAssertNil(session.lastHDRMergeError)
        let report = try XCTUnwrap(session.lastHDRMergeReport)
        XCTAssertEqual(report.frameCount, 3)
        XCTAssertEqual(try rowCount(), beforeRows + 1)
        XCTAssertEqual(session.selection, [report.assetID])
        let task = try XCTUnwrap(session.backgroundTasks.tasks.last)
        XCTAssertEqual(task.state, .finished)
        XCTAssertNil(controller.model)
        XCTAssertFalse(controller.window?.isVisible ?? true)
        print("⑧ cancel during composing: window closed, background finished task=\(task.state.rawValue)")
    }

    // MARK: - ⑨ closing during analysis cancels the token

    func testClosingWindowDuringAnalysisCancelsTokenAndStartsNoMerge() throws {
        let assets = try makeSession(dng: 3)
        let fake = FakeHDRPreviewSession()
        let factory = FakeHDRPreviewSessionFactory(session: fake)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        factory.gate = gate
        let (controller, model) = try presentViaFactory(assets, factory: factory)
        XCTAssertTrue(pumpUntil(2) { factory.callCount == 1 })
        let token = try XCTUnwrap(factory.lastToken)
        XCTAssertEqual(model.phase, .analyzing)
        let beforeRows = try rowCount()

        let window = try XCTUnwrap(controller.window)
        window.close()
        XCTAssertTrue(pumpUntil(2) { controller.model == nil }, "windowWillClose 清空 model")
        XCTAssertTrue(controller.presentedAssets.isEmpty)
        XCTAssertEqual(controller.window?.isVisible, false)
        XCTAssertThrowsError(try token.check(), "关闭窗口取消 token")
        XCTAssertTrue(pumpUntil(2) { factory.factoryExited }, "分析线程看到取消并退出")
        XCTAssertEqual(model.progressText, "")
        XCTAssertEqual(model.composeProgress, "")
        XCTAssertEqual(try rowCount(), beforeRows)
        XCTAssertEqual(session.hdrMergeRunCount, 0)
        XCTAssertFalse(session.isHDRMergeRunning)
        print("⑨ analyzing close: token cancelled, runCount=\(session.hdrMergeRunCount)")
    }

    // MARK: - ⑩ reuse / replacement

    func testWindowReuseSameSelectionReplacementAndOpenReuse() throws {
        let assets = try makeSession(dng: 4)
        let first = Array(assets.prefix(2))
        let second = Array(assets.suffix(2))
        let fake = FakeHDRPreviewSession()
        let factory = FakeHDRPreviewSessionFactory(session: fake)
        let (controller, model) = try presentViaFactory(first, factory: factory)
        XCTAssertTrue(pumpUntil(3) { model.phase == .ready })
        let window1 = try XCTUnwrap(controller.window)
        let callsBefore = fake.renderCalls.count

        // Same selection via present reuses window/model and does not render again.
        var d = HDRMergeWindowDependencies()
        d.offscreenForTesting = true
        d.sessionFactory = factory.make()
        controller.present(session: session, assets: first, dependencies: d)
        XCTAssertTrue(controller.window === window1, "同选择复用同一 window")
        XCTAssertTrue(controller.model === model, "同选择不重建 model")
        XCTAssertEqual(fake.renderCalls.count, callsBefore, "同选择不重算")
        XCTAssertEqual(controller.presentedAssets.map(\.id), first.map(\.id))

        // open with the same selection also reuses.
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
        let oldDeghost = model.deghost
        model.selectDeghost(oldDeghost == .none ? .low : .none)
        XCTAssertEqual(model.renderCallCount, oldRenderCount, "旧 model 已作废")
        let window2 = try XCTUnwrap(controller.window)
        XCTAssertNotNil(window2)
        XCTAssertTrue(pumpUntil(3) { model2.phase == .ready })
        print("⑩ reuse/replace: oldClosed=\(!window1.isVisible) presented=\(controller.presentedAssets.map(\.filename))")
    }

    // MARK: - ⑪ real preview end-to-end

    func testRealPreviewEndToEndFromCommittedBracket() throws {
        let frames = try makeRealBracketSession()
        XCTAssertEqual(frames.count, 2)
        session.setSelection(Set(frames.map(\.id)), anchor: frames[0].id)
        let chosen = session.selectedAssets
        XCTAssertEqual(chosen.count, 2)

        var d = HDRMergeWindowDependencies()
        d.offscreenForTesting = true
        let controller = HDRMergeWindowController()
        controllers.append(controller)
        let start = Date()
        controller.present(session: session, assets: chosen, dependencies: d)
        let model = try XCTUnwrap(controller.model)

        XCTAssertTrue(pumpUntil(180) {
            if model.phase == .ready { return true }
            if case .failed = model.phase { return true }
            return false
        }, "真实预览 180 s 内未 ready；phase=\(model.phase)")
        if case .failed(let message) = model.phase {
            XCTFail("真实预览失败：\(message)")
            return
        }
        let readySeconds = Date().timeIntervalSince(start)
        XCTAssertEqual(model.phase, .ready)
        let image = try XCTUnwrap(model.previewImage)
        XCTAssertEqual(max(image.width, image.height), 1024)
        XCTAssertEqual(model.previewWidth, 1024)
        XCTAssertGreaterThan(model.previewHeight, 0)
        XCTAssertGreaterThanOrEqual(model.ghostFraction, 0)
        XCTAssertEqual(model.renderCallCount, 1)
        XCTAssertEqual(model.deghost, .medium)
        XCTAssertTrue(model.statusText.contains("预览 1024 ×"), "status=\(model.statusText)")

        let window = try XCTUnwrap(controller.window)
        makeInteractive(window)
        let host = try hostView(controller)
        let segmented = try segmentedControl(in: host)
        XCTAssertEqual(segmented.selectedSegment, 2)
        let switchStart = Date()
        selectSegment(3, in: segmented)
        XCTAssertTrue(pumpUntil(180) {
            model.renderCallCount == 2 && model.deghost == .high && model.phase == .ready
        }, "切到「去鬼影：高」180 s 内未 ready；phase=\(model.phase)")
        let switchSeconds = Date().timeIntervalSince(switchStart)
        XCTAssertNotNil(model.previewImage)
        XCTAssertEqual(max(model.previewWidth, model.previewHeight), 1024)
        XCTAssertTrue(model.statusText.contains("预览 1024 ×"), "切换后 status=\(model.statusText)")
        XCTAssertGreaterThanOrEqual(model.ghostFraction, 0)
        print(String(format: "⑪ real preview: firstReady=%.2fs switchHigh=%.2fs size=%dx%d ghost=%.4f status=%@",
                     readySeconds, switchSeconds, model.previewWidth, model.previewHeight,
                     model.ghostFraction, model.statusText))
    }
}
