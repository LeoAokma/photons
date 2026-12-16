import XCTest
import AppKit
import SwiftUI
import PhotonsCore
@testable import PhotonsUI

/// 615 — 克隆画笔 = 手动选克隆点：先点选克隆点，再以它为源落点修复。
///
/// The clone brush used to differ from heal only in the kernel blend (`mode == .clone` while the
/// source was still auto-searched/defaulted), so the user saw 「功能和修复一样」. The contract now is:
/// selecting 克隆 starts a source-pick phase; the first canvas click picks the clone source without
/// placing a spot or writing history; every later click lands a `.clone` spot whose `sourceOffset`
/// points back at that picked source (S1 raw short-edge units), with no `searchSource`.
@MainActor
final class HealCloneBrush615Tests: XCTestCase {

    private var workDir: URL!
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-heal-615-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        HealClone615.usesManualSource = true
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private func frame(width: Int = 64, height: Int = 64) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v = Float16(0.35 + 0.3 * Double(x + y) / Double(width + height))
                let o = (y * width + x) * 4
                rgba[o] = v; rgba[o + 1] = v; rgba[o + 2] = v; rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-615")
    }

    // MARK: - 1. pick source first, then clone from it

    func testCloneBrushPicksSourceFirstThenClonesFromIt() throws {
        let s = CatalogSession()
        s.healTool = true
        s.healToolMode = .heal
        s.selectHealBrush(.clone)
        s.autoHealSource = true
        let image = frame()
        s.healFrameProvider = { image }
        let historyBefore = s.history.count

        let pClone = NormalizedPoint(0.3, 0.4)
        let pTarget = NormalizedPoint(0.6, 0.5)
        let p2 = NormalizedPoint(0.7, 0.55)

        // First click picks the clone source: no spot, no history, no search.
        let first = s.addHealSpot(at: pClone)
        XCTAssertNil(first, "first clone click picks the source, it does not place a spot")
        XCTAssertTrue(s.edit.healSpots.isEmpty)
        XCTAssertEqual(s.history.count, historyBefore, "picking a source must not write history")
        XCTAssertEqual(s.healCloneSource, pClone)
        XCTAssertEqual(s.healSourceSearchCount, 0, "picking a source must not run searchSource")

        // Second click lands a clone spot whose source is the picked point.
        let second = try XCTUnwrap(s.addHealSpot(at: pTarget))
        XCTAssertEqual(second.center, pTarget)
        XCTAssertEqual(second.mode, .clone)
        let expected1 = HealSpot.cloneSourceOffset(clone: pClone, center: pTarget,
                                                   sourceSize: s.maskSourceSize)
        XCTAssertEqual(second.sourceOffset.x, expected1.x, accuracy: 1e-12)
        XCTAssertEqual(second.sourceOffset.y, expected1.y, accuracy: 1e-12)
        XCTAssertEqual(s.edit.healSpots.count, 1)
        XCTAssertEqual(s.history.count, historyBefore + 1)
        XCTAssertEqual(s.selectedHealSpotID, second.id)
        XCTAssertEqual(s.healSourceSearchCount, 0, "clone placement must not search a source")

        // Third click reuses the same picked source.
        let third = try XCTUnwrap(s.addHealSpot(at: p2))
        let expected2 = HealSpot.cloneSourceOffset(clone: pClone, center: p2,
                                                   sourceSize: s.maskSourceSize)
        XCTAssertEqual(third.sourceOffset.x, expected2.x, accuracy: 1e-12)
        XCTAssertEqual(third.sourceOffset.y, expected2.y, accuracy: 1e-12)
        XCTAssertEqual(third.mode, .clone)
        XCTAssertEqual(s.edit.healSpots.count, 2)
        XCTAssertEqual(s.history.count, historyBefore + 2)
        XCTAssertEqual(s.healSourceSearchCount, 0)
    }

    // MARK: - 2. offset units

    func testCloneSourceOffsetUsesRawShortEdgeUnits() {
        let landscape = ImageSize(width: 6000, height: 4000)
        // Horizontal delta: dx = 0.1 * 6000 / 4000 = 0.15.
        let horizontal = HealSpot.cloneSourceOffset(
            clone: NormalizedPoint(0.6, 0.5), center: NormalizedPoint(0.5, 0.5),
            sourceSize: landscape)
        XCTAssertEqual(horizontal.x, 0.15, accuracy: 1e-12)
        XCTAssertEqual(horizontal.y, 0, accuracy: 1e-12)

        // Vertical delta: dy = 0.1 * 4000 / 4000 = 0.1.
        let vertical = HealSpot.cloneSourceOffset(
            clone: NormalizedPoint(0.5, 0.6), center: NormalizedPoint(0.5, 0.5),
            sourceSize: landscape)
        XCTAssertEqual(vertical.x, 0, accuracy: 1e-12)
        XCTAssertEqual(vertical.y, 0.1, accuracy: 1e-12)

        // Diagonal + negative direction.
        let diagonal = HealSpot.cloneSourceOffset(
            clone: NormalizedPoint(0.2, 0.3), center: NormalizedPoint(0.5, 0.5),
            sourceSize: landscape)
        XCTAssertEqual(diagonal.x, -0.45, accuracy: 1e-12)
        XCTAssertEqual(diagonal.y, -0.2, accuracy: 1e-12)

        // Portrait: raw short edge is still 4000 on x, while y scales by 6000 / 4000.
        let portrait = ImageSize(width: 4000, height: 6000)
        let portraitVertical = HealSpot.cloneSourceOffset(
            clone: NormalizedPoint(0.5, 0.6), center: NormalizedPoint(0.5, 0.5),
            sourceSize: portrait)
        XCTAssertEqual(portraitVertical.x, 0, accuracy: 1e-12)
        XCTAssertEqual(portraitVertical.y, 0.15, accuracy: 1e-12)
        let portraitHorizontal = HealSpot.cloneSourceOffset(
            clone: NormalizedPoint(0.6, 0.5), center: NormalizedPoint(32.0 / 64.0, 0.5),
            sourceSize: portrait)
        XCTAssertEqual(portraitHorizontal.x, 0.1, accuracy: 1e-12)
        XCTAssertEqual(portraitHorizontal.y, 0, accuracy: 1e-12)
    }

    // MARK: - 3. selecting a brush starts fresh; reselect and tool switches clear; heal unchanged

    func testSelectingCloneStartsUnpickedAndReselectClears() throws {
        let s = CatalogSession()
        s.healTool = true
        s.healToolMode = .heal
        s.selectHealBrush(.clone)
        let p = NormalizedPoint(0.35, 0.45)

        XCTAssertNil(s.addHealSpot(at: p))
        XCTAssertEqual(s.healCloneSource, p)
        XCTAssertTrue(s.isPickingCloneSource == false)

        s.selectHealBrush(.heal)
        XCTAssertTrue(s.isPickingCloneSource == false)
        s.selectHealBrush(.clone)
        XCTAssertNil(s.healCloneSource, "selecting the clone brush always starts unpicked")
        XCTAssertTrue(s.isPickingCloneSource)

        // Reselect clears without touching history.
        XCTAssertNil(s.addHealSpot(at: p))
        let before = s.history.count
        s.reselectHealCloneSource()
        XCTAssertNil(s.healCloneSource)
        XCTAssertEqual(s.history.count, before, "reselect is pure view state")

        // Switching to red-eye and back clears.
        XCTAssertNil(s.addHealSpot(at: p))
        s.healToolMode = .redeye
        s.healToolMode = .heal
        XCTAssertNil(s.healCloneSource)

        // Switching to a mask tool clears.
        XCTAssertNil(s.addHealSpot(at: p))
        s.maskTool = .brush
        XCTAssertNil(s.healCloneSource)
        s.maskTool = .off

        // The heal path is unchanged: auto source off => immediate spot with default (2r, 0).
        s.selectHealBrush(.heal)
        s.autoHealSource = false
        let radius = 0.03
        let spot = try XCTUnwrap(s.addHealSpot(at: NormalizedPoint(0.5, 0.5), radius: radius))
        XCTAssertEqual(spot.mode, .heal)
        XCTAssertEqual(spot.center, NormalizedPoint(0.5, 0.5))
        XCTAssertEqual(spot.sourceOffset.x.bitPattern, (radius * 2).bitPattern)
        XCTAssertEqual(spot.sourceOffset.y.bitPattern, Double(0).bitPattern)
    }

    // MARK: - 4. the picker no longer rewrites an existing spot

    func testPickerDoesNotRewriteAnExistingSpot() throws {
        let s = CatalogSession()
        let spot = try XCTUnwrap(s.addHealSpot(at: NormalizedPoint(0.5, 0.5), radius: 0.03))
        s.selectedHealSpotID = spot.id
        XCTAssertEqual(s.edit.healSpots.first?.mode, .heal)
        let historyBefore = s.history.count

        s.selectHealBrush(.clone)
        XCTAssertEqual(s.edit.healSpots.first?.mode, .heal,
                       "the picker chooses the next brush; it must not rewrite an existing spot")
        XCTAssertEqual(s.history.count, historyBefore)
    }

    // MARK: - 5. card: clone status, reselect button, hidden auto-source toggle

    func testCloneCardShowsPickStatusAndReselectButton() throws {
        let heal = try Self.source("Sources/PhotonsUI/HealCardPanel.swift")
        XCTAssertTrue(heal.contains("inspector.heal.clone.status"))
        XCTAssertTrue(heal.contains("inspector.heal.clone.reselect"))
        XCTAssertTrue(heal.contains("先在画布上点选克隆点"))
        XCTAssertTrue(heal.contains("克隆点已选 — 点击画布以克隆点为源修复"))
        XCTAssertTrue(heal.contains("重选克隆点"))
        XCTAssertTrue(heal.contains("if !cloneBrush"), "auto-source toggle is hidden in clone mode")

        let s = CatalogSession()
        s.healTool = true
        s.healToolMode = .heal
        s.selectHealBrush(.clone)
        let (window, host) = Self.host(HealCardPanel(session: s),
                                       size: CGSize(width: 330, height: 500))
        defer { window.contentView = nil }
        Self.settle(host)

        let status = try XCTUnwrap(Self.view(withAccessibilityID: "inspector.heal.clone.status", in: host)
                                      as? HealCloneProbe)
        XCTAssertEqual(status.value, "先在画布上点选克隆点")
        XCTAssertNil(Self.view(withAccessibilityID: "inspector.heal.clone.reselect", in: host),
                     "no reselect button until a clone source is picked")
        let identifiers = Self.allViews(in: host).compactMap { $0.accessibilityIdentifier() }
        XCTAssertFalse(identifiers.contains("inspector.heal.autoSource"),
                       "clone mode has no auto source toggle")

        let p = NormalizedPoint(0.4, 0.6)
        XCTAssertNil(s.addHealSpot(at: p))
        XCTAssertEqual(s.healCloneSource, p)
        Self.settle(host)
        XCTAssertEqual(status.value, "克隆点已选 — 点击画布以克隆点为源修复")
        let reselect = try XCTUnwrap(Self.view(withAccessibilityID: "inspector.heal.clone.reselect", in: host)
                                        as? HealCloneProbe)
        Self.click(reselect, in: window)
        Self.settle(host)
        XCTAssertNil(s.healCloneSource, "clicking 重选克隆点 drops the picked source")
        XCTAssertEqual(s.edit.healSpots.count, 0)
    }

    // MARK: - 6. the canvas source marker follows the mapping

    private struct Harness {
        let loupe: LoupeController
        let session: CatalogSession
        let window: NSWindow
    }

    private func makeLoupe() throws -> Harness {
        _ = NSApplication.shared
        let image = frame(width: 600, height: 400)
        let (session, _) = try CropUITestSupport.makeSession(in: workDir,
                                                            width: image.width, height: image.height)
        let loupe = LoupeController(session: session)
        loupe.autoRenderEnabled = false
        loupe.collectsHistogram = false
        let window = TestWindows.make(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = loupe.view
        loupe.canvasView.frame = window.contentLayoutRect
        windows.append(window)
        TestWindows.show(window)
        loupe.view.layoutSubtreeIfNeeded()
        CropUITestSupport.pump(0.05)
        loupe.installDecodedRungForTesting(image, scale: 1)
        loupe.publishIngestedSourceForTesting(
            rung: ImageSize(width: image.width, height: image.height), decodeScale: 1)
        CropUITestSupport.pump(0.05)
        return Harness(loupe: loupe, session: session, window: window)
    }

    private func centre(_ loupe: LoupeController) -> CGPoint {
        CGPoint(x: loupe.canvasView.bounds.midX, y: loupe.canvasView.bounds.midY)
    }

    private func setActualZoom(_ loupe: LoupeController, _ zoom: Double) {
        loupe.zoom(to: zoom, aroundView: centre(loupe))
        CropUITestSupport.pump(0.05)
    }

    private func expectedCenter(_ loupe: LoupeController, session: CatalogSession,
                                source: NormalizedPoint) throws -> CGPoint {
        let mapping = try XCTUnwrap(loupe.healSourceMapping())
        let turns = session.edit.geometry.quarterTurns
        let turned = HealSpot.turnedPoint(fromSource: source, quarterTurns: turns)
        return try XCTUnwrap(mapping.viewPoint(forTurnedSourcePoint: turned))
    }

    func testCloneSourceMarkerFollowsTheMapping() throws {
        let h = try makeLoupe()
        h.session.healTool = true
        h.session.healToolMode = .heal
        h.session.selectHealBrush(.clone)

        let cloneSource = NormalizedPoint(0.33, 0.42)
        h.session.healCloneSource = cloneSource
        CropUITestSupport.pump(0.05)
        XCTAssertTrue(h.loupe.cloneSourceMarkerIsVisible)
        let expected = try expectedCenter(h.loupe, session: h.session, source: cloneSource)
        let actual = h.loupe.cloneSourceMarkerCenter
        XCTAssertEqual(Double(actual.x), Double(expected.x), accuracy: 0.5)
        XCTAssertEqual(Double(actual.y), Double(expected.y), accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(h.loupe.cloneSourceMarkerPolygon.count, 3)

        // Zooming keeps the marker visible and mapped to the same source point.
        setActualZoom(h.loupe, 1)
        let atOne = h.loupe.cloneSourceMarkerCenter
        let expectedAtOne = try expectedCenter(h.loupe, session: h.session, source: cloneSource)
        XCTAssertEqual(Double(atOne.x), Double(expectedAtOne.x), accuracy: 0.5)
        XCTAssertEqual(Double(atOne.y), Double(expectedAtOne.y), accuracy: 0.5)
        XCTAssertTrue(h.loupe.cloneSourceMarkerIsVisible)

        setActualZoom(h.loupe, 2)
        XCTAssertTrue(h.loupe.cloneSourceMarkerIsVisible)
        let atTwo = h.loupe.cloneSourceMarkerCenter
        let expectedAtTwo = try expectedCenter(h.loupe, session: h.session, source: cloneSource)
        XCTAssertEqual(Double(atTwo.x), Double(expectedAtTwo.x), accuracy: 0.5)
        XCTAssertEqual(Double(atTwo.y), Double(expectedAtTwo.y), accuracy: 0.5)
        XCTAssertGreaterThan(abs(Double(atTwo.x) - Double(atOne.x))
                             + abs(Double(atTwo.y) - Double(atOne.y)), 1.0,
                             "the marker actually moved with the zoom mapping")

        // Reselect hides it; picking a new source shows the new point.
        h.session.reselectHealCloneSource()
        CropUITestSupport.pump(0.05)
        XCTAssertFalse(h.loupe.cloneSourceMarkerIsVisible)

        let newSource = NormalizedPoint(0.52, 0.48)
        h.session.healCloneSource = newSource
        CropUITestSupport.pump(0.05)
        XCTAssertTrue(h.loupe.cloneSourceMarkerIsVisible)
        let newActual = h.loupe.cloneSourceMarkerCenter
        let newExpected = try expectedCenter(h.loupe, session: h.session, source: newSource)
        XCTAssertEqual(Double(newActual.x), Double(newExpected.x), accuracy: 0.5)
        XCTAssertEqual(Double(newActual.y), Double(newExpected.y), accuracy: 0.5)

        // Switching the brush hides the marker.
        h.session.selectHealBrush(.heal)
        CropUITestSupport.pump(0.05)
        XCTAssertFalse(h.loupe.cloneSourceMarkerIsVisible)
    }

    // MARK: - 7. reverse gate

    func testReverseGateRestoresPre615AndShippedValueIsTrue() throws {
        XCTAssertTrue(HealClone615.usesManualSource, "shipped value must be true")

        HealClone615.usesManualSource = false
        defer { HealClone615.usesManualSource = true }

        let s = CatalogSession()
        s.healTool = true
        s.healToolMode = .heal
        s.selectHealBrush(.clone)
        s.autoHealSource = false
        let first = s.addHealSpot(at: NormalizedPoint(0.3, 0.4))
        XCTAssertNotNil(first, "gate off: pre-615 clone click lands immediately (test 1 goes red)")
        XCTAssertNil(s.healCloneSource)

        let h = try makeLoupe()
        h.session.healTool = true
        h.session.healToolMode = .heal
        h.session.selectHealBrush(.clone)
        h.session.healCloneSource = NormalizedPoint(0.33, 0.42)
        CropUITestSupport.pump(0.05)
        XCTAssertFalse(h.loupe.cloneSourceMarkerIsVisible,
                       "gate off: no clone-source marker (test 6 goes red)")

        // Restore and re-green both conditions.
        HealClone615.usesManualSource = true
        let s2 = CatalogSession()
        s2.healTool = true
        s2.healToolMode = .heal
        s2.selectHealBrush(.clone)
        s2.autoHealSource = false
        XCTAssertNil(s2.addHealSpot(at: NormalizedPoint(0.3, 0.4)))
        XCTAssertEqual(s2.healCloneSource, NormalizedPoint(0.3, 0.4))
        XCTAssertTrue(h.loupe.cloneSourceMarkerIsVisible)
    }

    // MARK: - hosted helpers

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(path), encoding: .utf8)
    }

    private static func host<V: View>(_ view: V, size: CGSize) -> (NSWindow, NSHostingView<V>) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = TestWindows.make(contentRect: host.frame, styleMask: [.borderless],
                                      backing: .buffered, defer: true)
        window.contentView = host
        TestWindows.show(window, key: true)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private static func allViews(in root: NSView) -> [NSView] {
        var out = [root]
        for child in root.subviews { out += allViews(in: child) }
        return out
    }

    private static func view(withAccessibilityID id: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == id { return root }
        for child in root.subviews {
            if let found = view(withAccessibilityID: id, in: child) { return found }
        }
        return nil
    }

    private static func settle(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()
    }

    private static func click(_ target: NSView, in window: NSWindow) {
        TestWindows.show(window, key: true)
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)),
                                 (NSEvent.EventType.leftMouseUp, Float(0))] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 1, clickCount: 1,
                                                 pressure: pressure) else { continue }
            window.sendEvent(event)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
}
