import XCTest
import SwiftUI
import AppKit
import PhotonsCatalog
import PhotonsCore
import PhotonsLocalization
@testable import PhotonsUI

/// 派单 785 — 校正卡的两枚自动按钮（自动色差 / 自动暗角），以及「自动调整」命名清理。
@MainActor
final class OpticsEstimateCardTests: XCTestCase {

    private static let panelHeight: CGFloat = 2600
    private var windows: [NSWindow] = []

    override func tearDown() {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        super.tearDown()
    }

    // MARK: - fixtures

    private func rawFixture() throws -> URL {
        let candidates = [
            ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"],
            NSString(string: "~/Desktop/test/L1030433.dng").expandingTildeInPath,
        ].compactMap { $0 }
        for c in candidates where FileManager.default.isReadableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        throw XCTSkip("no RAW fixture; set PHOTONS_TEST_RAW")
    }

    private func makeController(url: URL, identity: String,
                                session: CatalogSession) throws -> LoupeController {
        session.mode = .loupe
        let loupe = LoupeController(session: session)
        loupe.autoRenderEnabled = false
        _ = loupe.view
        _ = try loupe.makeFrame(url: url, viewport: ImageSize(width: 800, height: 600),
                                decodeScale: 0.125, edit: session.edit)
        return loupe
    }

    @discardableResult
    private func host(_ view: InspectorView) -> NSHostingView<InspectorView> {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 330, height: Self.panelHeight)
        let window = TestWindows.make(contentRect: host.frame, styleMask: [.borderless],
                                      backing: .buffered, defer: true)
        window.contentView = host
        windows.append(window)
        TestWindows.show(window, key: true)
        host.layoutSubtreeIfNeeded()
        pump(0.05)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func pump(_ seconds: TimeInterval = 0.005) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: - synthetic buffers

    /// CPU copy of `s3_vignette.metal`'s gain at normalised radius `d` (corner = 1), same formula
    /// as `VignetteEstimatorTests`.
    private func vignetteGainModel(d: Double, amount: Double, midpoint: Double, feather: Double) -> Double {
        let inner = min(1.0, max(0.0, midpoint / 100.0))
        let f = min(1.0, max(0.02, feather / 100.0))
        let hw = max(f * 0.5 * (1.0 - inner), 0.002)
        let lo = inner - hw
        let hi = inner + hw
        let t = min(1.0, max(0.0, (d - lo) / (hi - lo)))
        let s = t * t * (3.0 - 2.0 * t)
        return min(4.0, max(0.0, 1.0 + amount / 100.0 * s))
    }

    private func syntheticVignetteImage(width: Int = 384, height: Int = 256,
                                        amount: Double, midpoint: Double, feather: Double) -> LinearImage {
        let norm = 0.5 * hypot(Double(width), Double(height))
        let cx = Double(width) / 2.0
        let cy = Double(height) / 2.0
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let dy = Double(y) + 0.5 - cy
            for x in 0..<width {
                let dx = Double(x) + 0.5 - cx
                let d = hypot(dx, dy) / norm
                let gain = vignetteGainModel(d: d, amount: amount, midpoint: midpoint, feather: feather)
                let v = 0.20 / gain
                let o = (y * width + x) * 4
                rgba[o] = Float16(v)
                rgba[o + 1] = Float16(v)
                rgba[o + 2] = Float16(v)
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-785")
    }

    private func scene(_ x: Double, _ y: Double, cx: Double, cy: Double, halfDiagonal: Double) -> Double {
        let u = (x - cx) / halfDiagonal
        let v = (y - cy) / halfDiagonal
        let rho = (u * u + v * v).squareRoot()
        let theta = atan2(v, u)
        let rings = sin(150.0 * rho * rho)
        let angular = sin(5.0 * theta + 11.0 * rho)
        return 0.5 + 0.34 * rings + 0.08 * angular
    }

    private func syntheticCAImage(width: Int = 512, height: Int = 384,
                                  redAlpha: Double, blueAlpha: Double) -> LinearImage {
        let cx = Double(width - 1) * 0.5
        let cy = Double(height - 1) * 0.5
        let halfDiagonal = (cx * cx + cy * cy).squareRoot()
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let dy = Double(y) - cy
            for x in 0..<width {
                let dx = Double(x) - cx
                let o = (y * width + x) * 4
                let g = scene(Double(x), Double(y), cx: cx, cy: cy, halfDiagonal: halfDiagonal)
                let r = scene(cx + dx / (1 + redAlpha), cy + dy / (1 + redAlpha),
                              cx: cx, cy: cy, halfDiagonal: halfDiagonal)
                let b = scene(cx + dx / (1 + blueAlpha), cy + dy / (1 + blueAlpha),
                              cx: cx, cy: cy, halfDiagonal: halfDiagonal)
                rgba[o] = Float16(min(max(r, 0), 1))
                rgba[o + 1] = Float16(min(max(g, 0), 1))
                rgba[o + 2] = Float16(min(max(b, 0), 1))
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic-785")
    }

    // MARK: - ① 卡头两枚 wand、同族、无边框、不加行

    func testCorrectionCardShowsTwoWandButtonsInTheSameFamilyAndAddsNoRows() throws {
        let host = host(InspectorView(session: CatalogSession()))

        let probes = Self.allViews(in: host).compactMap { $0 as? CorrectionAutoProbe }
        XCTAssertEqual(probes.count, 2, "校正卡头应恰有两枚自动探针")
        XCTAssertEqual(Set(probes.map(\.kind)), ["ca", "vignette"], "两枚探针分别是色差与暗角")
        for probe in probes {
            let icon = probe.convert(probe.bounds, to: host)
            print(String(format: "785 geometry · %@ (%.2f, %.2f, %.2f×%.2f)",
                         probe.kind, icon.minX, icon.minY, icon.width, icon.height))
            XCTAssertGreaterThanOrEqual(icon.width, 18, "命中区 ≥ 18 pt 宽")
            XCTAssertGreaterThanOrEqual(icon.height, 18, "命中区 ≥ 18 pt 高")
            XCTAssertFalse(probe.hasBorder, "裸图标：没有底、没有边、没有胶囊（同一族）")
        }

        // 校正卡「色差 R」数值行：两枚探针都在它上方，且不挤进标题区域。
        let row = try XCTUnwrap(Self.view(in: host, id: "inspector.detail.色差 R"),
                                "校正卡第一行 色差 R 没有渲染出来")
        let rowValue = row.convert(row.bounds, to: host)
        for probe in probes {
            let icon = probe.convert(probe.bounds, to: host)
            XCTAssertLessThan(icon.midY, rowValue.midY, "\(probe.kind) 探针必须在 色差 R 行上方")
            XCTAssertGreaterThanOrEqual(icon.maxX, rowValue.minX, "\(probe.kind) 探针不得挤进标题区域")
        }

        // 既有 LightAutoProbe 断言不被污染：仍恰有 2 个（明暗卡 + 色彩卡）。
        let lightProbes = Self.allViews(in: host).compactMap { $0 as? LightAutoProbe }
        XCTAssertEqual(lightProbes.count, 2, "LightAutoProbe 仍恰为 2 个，新按钮不复用它")

        // 行表不变：仍是五根行。
        XCTAssertEqual(InspectorView.correctionRows.map(\.title),
                       ["色差 R", "色差 B", "暗角", "暗角中点", "暗角羽化"])

        let source = try String(contentsOf: Self.inspectorSource, encoding: .utf8)
        XCTAssertTrue(source.contains("inspector.correction.autoCA"))
        XCTAssertTrue(source.contains("inspector.correction.autoVignette"))
        XCTAssertTrue(source.contains("loupe?.autoLateralCA()"))
        XCTAssertTrue(source.contains("loupe?.autoVignette()"))
        XCTAssertTrue(source.contains("spec.section == .correction"))
        XCTAssertTrue(source.contains("CorrectionAutoProbeHost(kind: \"ca\")"))
        XCTAssertTrue(source.contains("CorrectionAutoProbeHost(kind: \"vignette\")"))
    }

    // MARK: - ② 自动暗角：三值一次写、一条历史、幂等、可撤销

    func testVignetteEstimateWritesThreeSlidersOneHistoryRowIdempotentAndUndoable() throws {
        let url = try rawFixture()
        let session = CatalogSession()
        let loupe = try makeController(url: url, identity: "785-vignette", session: session)
        loupe.opticsEstimateImageForTesting = syntheticVignetteImage(amount: 30, midpoint: 40, feather: 80)

        session.applyEdit {
            $0.optics.caRed = 0.0007
            $0.light.exposure = 0.35
            $0.effects.grain = 11
            $0.effects.texture = 9
        }
        XCTAssertTrue(session.commitEdit(label: "原照"))
        let before = session.edit
        let historyBefore = session.history.count

        let est = try XCTUnwrap(loupe.autoVignette(), "合成暗角图必须给出估计")
        print(String(format: "785 autoVignette · amount %.1f midpoint %.1f feather %.1f cornerGain %.4f residual %.4f samples %d",
                     est.amount, est.midpoint, est.feather, est.cornerGain, est.residual, est.samples))
        XCTAssertEqual(est.amount, 30, accuracy: 2)
        XCTAssertEqual(est.midpoint, 40, accuracy: 4)
        XCTAssertEqual(est.feather, 80, accuracy: 10)
        XCTAssertEqual(loupe.lastVignetteEstimateForTesting, est)

        let after = session.edit
        XCTAssertEqual(after.effects.vignetteAmount, est.amount)
        XCTAssertEqual(after.effects.vignetteMidpoint, est.midpoint)
        XCTAssertEqual(after.effects.vignetteFeather, est.feather)
        XCTAssertEqual(after.optics, before.optics, "自动暗角不得碰 optics")
        XCTAssertEqual(after.light, before.light)
        XCTAssertEqual(after.color, before.color)
        XCTAssertEqual(after.geometry, before.geometry)
        XCTAssertEqual(after.effects.grain, before.effects.grain)
        XCTAssertEqual(after.effects.texture, before.effects.texture)
        XCTAssertEqual(session.history.count, historyBefore + 1, "一次点击 = 一条历史")
        XCTAssertEqual(session.history.currentSnapshot?.label, "暗角 · 自动")

        let settled = session.edit
        XCTAssertNil(loupe.autoVignette(), "第二次点击与文档相同 ⇒ no-op")
        XCTAssertEqual(session.history.count, historyBefore + 1, "no-op 不加历史")
        XCTAssertEqual(session.edit, settled, "no-op 不改文档")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edit, before, "一次撤销回到点击前")
    }

    // MARK: - ③ 自动色差：两值一次写、一条历史、幂等、可撤销

    func testCAEstimateWritesBothSlidersOneHistoryRowIdempotentAndUndoable() throws {
        let url = try rawFixture()
        let session = CatalogSession()
        let loupe = try makeController(url: url, identity: "785-ca", session: session)
        loupe.opticsEstimateImageForTesting = syntheticCAImage(redAlpha: 0.002, blueAlpha: -0.0015)

        session.applyEdit {
            $0.optics.caRed = -0.0003
            $0.optics.caBlue = 0.0002
            $0.effects.vignetteAmount = 17
            $0.effects.vignetteMidpoint = 33
            $0.effects.vignetteFeather = 44
            $0.effects.grain = 11
            $0.effects.texture = 9
            $0.light.exposure = 0.35
            $0.light.blackOffset = 0.004
            $0.color.vibrance = -20
            $0.geometry.quarterTurns = 1
        }
        XCTAssertTrue(session.commitEdit(label: "原照"))
        let before = session.edit
        let historyBefore = session.history.count

        let est = try XCTUnwrap(loupe.autoLateralCA(), "合成横向色散图必须给出估计")
        print(String(format: "785 autoLateralCA · red %@ blue %@ scoreRed %.4f scoreBlue %.4f samples %d",
                     est.red.map { String(format: "%.6f", $0) } ?? "none",
                     est.blue.map { String(format: "%.6f", $0) } ?? "none",
                     est.scoreRed, est.scoreBlue, est.samples))
        XCTAssertEqual(est.red ?? .nan, 0.002, accuracy: 2e-4)
        XCTAssertEqual(est.blue ?? .nan, -0.0015, accuracy: 2e-4)
        XCTAssertEqual(loupe.lastLateralCAEstimateForTesting, est)

        let after = session.edit
        XCTAssertEqual(after.optics.caRed, 0.002, accuracy: 2e-4)
        XCTAssertEqual(after.optics.caBlue, -0.0015, accuracy: 2e-4)
        XCTAssertEqual(after.effects, before.effects, "自动色差不得碰 effects（含暗角）")
        XCTAssertEqual(after.light, before.light)
        XCTAssertEqual(after.color, before.color)
        XCTAssertEqual(after.geometry, before.geometry)
        XCTAssertEqual(session.history.count, historyBefore + 1, "一次点击 = 一条历史")
        XCTAssertEqual(session.history.currentSnapshot?.label, "色差 · 自动")

        let settled = session.edit
        XCTAssertNil(loupe.autoLateralCA(), "第二次点击与文档相同 ⇒ no-op")
        XCTAssertEqual(session.history.count, historyBefore + 1, "no-op 不加历史")
        XCTAssertEqual(session.edit, settled, "no-op 不改文档")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edit, before, "一次撤销回到点击前")
    }

    // MARK: - ④ 真实点击：两枚按钮各自只驱动自己的估计

    func testTheTwoButtonsDriveOnlyTheirOwnEstimate() throws {
        let url = try rawFixture()
        let session = CatalogSession()
        let loupe = try makeController(url: url, identity: "785-click", session: session)
        session.applyEdit {
            $0.optics.caRed = -0.0003
            $0.optics.caBlue = 0.0002
            $0.effects.vignetteAmount = 12
            $0.effects.vignetteMidpoint = 34
            $0.effects.vignetteFeather = 56
        }
        XCTAssertTrue(session.commitEdit(label: "原照"))
        let baseline = session.edit

        let hosted = host(InspectorView(session: session, loupe: loupe))

        // ① 注入暗角图 → 点 vignette 探针
        loupe.opticsEstimateImageForTesting = syntheticVignetteImage(amount: 30, midpoint: 40, feather: 80)
        let vignetteProbe = try XCTUnwrap(Self.probe(kind: "vignette", in: hosted))
        Self.click(vignetteProbe, in: hosted)
        pump(0.05)

        let afterVignette = session.edit
        XCTAssertNotEqual(afterVignette.effects.vignetteAmount, baseline.effects.vignetteAmount)
        XCTAssertNotEqual(afterVignette.effects.vignetteMidpoint, baseline.effects.vignetteMidpoint)
        XCTAssertNotEqual(afterVignette.effects.vignetteFeather, baseline.effects.vignetteFeather)
        XCTAssertEqual(afterVignette.optics, baseline.optics, "暗角按钮不得碰 optics")
        XCTAssertEqual(session.history.currentSnapshot?.label, "暗角 · 自动")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edit, baseline)

        // ② 换成 CA 图 → 点 ca 探针（同一控制器/窗口）
        loupe.opticsEstimateImageForTesting = syntheticCAImage(redAlpha: 0.002, blueAlpha: -0.0015)
        let caProbe = try XCTUnwrap(Self.probe(kind: "ca", in: hosted))
        Self.click(caProbe, in: hosted)
        pump(0.05)

        let afterCA = session.edit
        XCTAssertEqual(afterCA.optics.caRed, 0.002, accuracy: 2e-4)
        XCTAssertEqual(afterCA.optics.caBlue, -0.0015, accuracy: 2e-4)
        XCTAssertEqual(afterCA.effects.vignetteAmount, baseline.effects.vignetteAmount, "色差按钮不得碰暗角")
        XCTAssertEqual(afterCA.effects.vignetteMidpoint, baseline.effects.vignetteMidpoint)
        XCTAssertEqual(afterCA.effects.vignetteFeather, baseline.effects.vignetteFeather)
        XCTAssertEqual(session.history.currentSnapshot?.label, "色差 · 自动")
    }

    // MARK: - ⑤ 全局「自动调整」不碰 optics / 暗角，且历史名是「自动调整」

    func testGlobalAutoAdjustDoesNotTouchOpticsOrVignetteAndIsNamedAutoAdjust() throws {
        let url = try rawFixture()
        let session = CatalogSession()
        let loupe = try makeController(url: url, identity: "785-global", session: session)

        session.applyEdit {
            $0.optics.caRed = 0.0005
            $0.optics.caBlue = -0.0004
            $0.effects.vignetteAmount = 17
            $0.effects.vignetteMidpoint = 33
            $0.effects.vignetteFeather = 44
            $0.color.vibrance = -20
        }
        XCTAssertTrue(session.commitEdit(label: "原照"))
        let before = session.edit

        XCTAssertTrue(loupe.autoAll(), "自动调整在该 RAW 上必须给出结果")
        XCTAssertEqual(session.edit.optics, before.optics, "自动调整不得碰 optics")
        XCTAssertEqual(session.edit.effects.vignetteAmount.bitPattern, before.effects.vignetteAmount.bitPattern)
        XCTAssertEqual(session.edit.effects.vignetteMidpoint.bitPattern, before.effects.vignetteMidpoint.bitPattern)
        XCTAssertEqual(session.edit.effects.vignetteFeather.bitPattern, before.effects.vignetteFeather.bitPattern)
        XCTAssertEqual(session.history.currentSnapshot?.label, "自动调整")
        XCTAssertNotEqual(session.history.currentSnapshot?.label, "全部自动")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edit, before)

        XCTAssertTrue(loupe.autoDevelop(), "自动调整 autoDevelop 在该 RAW 上必须给出结果")
        XCTAssertEqual(session.edit.optics, before.optics, "autoDevelop 不得碰 optics")
        XCTAssertEqual(session.edit.effects.vignetteAmount.bitPattern, before.effects.vignetteAmount.bitPattern)
        XCTAssertEqual(session.edit.effects.vignetteMidpoint.bitPattern, before.effects.vignetteMidpoint.bitPattern)
        XCTAssertEqual(session.edit.effects.vignetteFeather.bitPattern, before.effects.vignetteFeather.bitPattern)
        XCTAssertEqual(session.history.currentSnapshot?.label, "自动调整")
    }

    // MARK: - ⑥ 色差估计应用文件 profile 后测残差（786）

    func testCAEstimateAccountsForTheProfileAfterItsWarp() throws {
        let url = try rawFixture()
        let session = CatalogSession()
        let loupe = try makeController(url: url, identity: "786-ca-profile", session: session)
        loupe.opticsEstimateImageForTesting = syntheticCAImage(redAlpha: 0.002, blueAlpha: -0.0015)
        loupe.opticsEstimateProfileForTesting = LensProfile(planes: [
            LensWarpPlane(kr0: 1.004, kr1: 0, kr2: 0, kr3: 0),
            .identity,
            .identity,
        ])

        session.applyEdit {
            $0.optics.caRed = -0.0003
            $0.optics.caBlue = 0.0002
            $0.effects.grain = 11
            $0.light.exposure = 0.35
        }
        XCTAssertTrue(session.commitEdit(label: "原照"))
        let before = session.edit
        let historyBefore = session.history.count

        let est = try XCTUnwrap(loupe.autoLateralCA(), "带 profile 的合成 CA 图必须给出残差估计")
        let expectedRed = (1.0 + 0.002) / 1.004 - 1.0
        print(String(format: "786 autoLateralCA profile: red %@ blue %@ expectedRed %.6f",
                     est.red.map { String(format: "%.6f", $0) } ?? "none",
                     est.blue.map { String(format: "%.6f", $0) } ?? "none",
                     expectedRed))
        let after = session.edit
        XCTAssertEqual(after.optics.caRed, expectedRed, accuracy: 3e-4)
        XCTAssertEqual(after.optics.caBlue, -0.0015, accuracy: 3e-4)
        XCTAssertEqual(session.history.count, historyBefore + 1, "一次点击 = 一条历史")
        XCTAssertEqual(session.history.currentSnapshot?.label, "色差 · 自动")

        XCTAssertNil(loupe.autoLateralCA(), "第二次点击与文档相同 ⇒ no-op")
        XCTAssertEqual(session.history.count, historyBefore + 1, "no-op 不加历史")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edit, before, "一次撤销回到点击前")
    }

    // MARK: - helpers

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // PhotonsUITests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // package root
    }

    private static var inspectorSource: URL {
        repoRoot.appendingPathComponent("Sources/PhotonsUI/InspectorView.swift")
    }

    private static func allViews(in root: NSView) -> [NSView] {
        var out = [root]
        for child in root.subviews { out += allViews(in: child) }
        return out
    }

    private static func view(in root: NSView, id: String) -> NSView? {
        allViews(in: root).first { $0.accessibilityIdentifier() == id }
    }

    private static func probe(kind: String, in host: NSView) -> CorrectionAutoProbe? {
        allViews(in: host).compactMap { $0 as? CorrectionAutoProbe }.first { $0.kind == kind }
    }

    /// A real click on whatever the SwiftUI button landed as: drive the window's own hit test at the
    /// probe's centre (same path as `AutoColorCard496Tests.click`).
    private static func click(_ probe: NSView, in host: NSView) {
        guard let window = host.window else { return }
        let point = probe.convert(CGPoint(x: probe.bounds.midX, y: probe.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1,
                                                 pressure: type == .leftMouseDown ? 1 : 0) else { continue }
            window.sendEvent(event)
        }
    }
}
