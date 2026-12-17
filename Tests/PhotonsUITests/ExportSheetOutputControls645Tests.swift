import XCTest
import AppKit
import SwiftUI
import PhotonsLocalization
@testable import PhotonsExport
@testable import PhotonsUI

/// 645 — 导出面板「输出后」折叠段接上 641/644 的两个新字段：
/// 重采样 picker + 输出锐化三滑杆（数额 / 半径 / 遮罩）。
/// 首屏 6 个常驻行不动，新控件只在展开后出现。
@MainActor
final class ExportSheetOutputControls645Tests: XCTestCase {

    final class MemoryDraftStore: ExportDraftPersistence.Store {
        var values: [String: Data] = [:]
        func exportDraftData(forKey key: String) -> Data? { values[key] }
        func setExportDraftData(_ data: Data?, forKey key: String) {
            if let data { values[key] = data } else { values.removeValue(forKey: key) }
        }
    }

    private var scratch: URL!
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-645-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for window in windows {
            window.makeFirstResponder(nil)
            window.orderOut(nil)
            window.contentView = nil
        }
        windows = []
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func model() -> ExportSheetModel {
        ExportSheetModel(presetStore: ExportPresetStore(directory: scratch),
                         draftStore: MemoryDraftStore())
    }

    private var allExpanded: ExportSectionCollapseStore {
        ExportSectionCollapseStore.memory([
            ExportSheetView.colourSection: true,
            ExportSheetView.hdrSection: true,
            ExportSheetView.afterSection: true
        ])
    }

    private var allCollapsed: ExportSectionCollapseStore {
        ExportSectionCollapseStore.memory([
            ExportSheetView.colourSection: false,
            ExportSheetView.hdrSection: false,
            ExportSheetView.afterSection: false
        ])
    }

    private struct Hosted {
        let host: NSHostingView<ExportSheetView>
        let window: NSWindow
    }

    private func host(model sheet: ExportSheetModel, expanded: Bool) throws -> Hosted {
        NSApplication.shared.setActivationPolicy(.accessory)
        let view = ExportSheetView(model: sheet,
                                   sectionStore: expanded ? allExpanded : allCollapsed)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0,
                            width: ExportRowGrid.panelWidth, height: ExportRowGrid.contentMaxHeight)
        let window = TestWindows.make(contentRect: host.frame, styleMask: [.titled],
                                      backing: .buffered, defer: false)
        window.contentView = host
        TestWindows.show(window, key: true)
        pump(hosted: host)
        windows.append(window)
        return Hosted(host: host, window: window)
    }

    private func pump(hosted host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        host.layoutSubtreeIfNeeded()
    }

    private func descendants(of root: NSView) -> [NSView] {
        var found: [NSView] = []
        for sub in root.subviews {
            found.append(sub)
            found += descendants(of: sub)
        }
        return found
    }

    private func gridProbes(_ kind: ExportRowGridProbe.Kind, in host: NSView) -> [ExportRowGridProbe] {
        descendants(of: host).compactMap { $0 as? ExportRowGridProbe }.filter { $0.kind == kind }
    }

    private func hasSliderProbe(_ kind: ExportSliderRowProbe.Kind, _ rowID: String,
                                in host: NSView) -> Bool {
        descendants(of: host).contains {
            guard let probe = $0 as? ExportSliderRowProbe else { return false }
            return probe.kind == kind && probe.rowID == rowID
        }
    }

    private func numberField(_ axID: String, in host: NSView) throws -> NumberTextField {
        let fields = descendants(of: host).compactMap { $0 as? NumberTextField }
        return try XCTUnwrap(fields.first { $0.accessibilityIdentifier() == axID },
                             "no NumberTextField for \(axID)")
    }

    private func type(_ text: String, into field: NumberTextField, in hosted: Hosted) throws {
        XCTAssertTrue(hosted.window.makeFirstResponder(field), "字段必须能成为第一响应者")
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "字段没有 field editor")
        editor.insertText(text, replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        hosted.host.layoutSubtreeIfNeeded()
    }

    private func sourceText() throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PhotonsUI/ExportSheet.swift"), encoding: .utf8)
    }


    // MARK: - 1. 重采样 picker

    func testResamplingPickerIsInAfterSectionAndWritesPreset() throws {
        let sheet = model()
        let hosted = try host(model: sheet, expanded: true)

        XCTAssertEqual(sheet.preset.resampling, .area, "默认重采样是面积平均")

        // 行探针必须在「导出后」段里渲染出来（把 Picker 删掉 / 移出折叠段都会红）。
        XCTAssertTrue(gridProbes(.row, in: hosted.host).contains { $0.rowID == "export.resampling" },
                      "export.resampling 行必须渲染")

        // 宿主树里的 SwiftUI menu Picker 不落成 NSPopUpButton；`.exportControlFont` 的探针就是
        // 挂在 Picker 上的那一层，删掉 Picker 探针也没了。
        let fontProbe = try XCTUnwrap(descendants(of: hosted.host)
            .compactMap { $0 as? ExportControlFontProbe }
            .first { $0.rowID == "export.resampling" && $0.kind == .picker },
            "export.resampling 的 Picker 没有渲染（缺 exportControlFont 探针）")

        let text = try sourceText()
        XCTAssertTrue(text.contains("Picker(\"\", selection: $model.preset.resampling)"),
                      "重采样 Picker 必须直接绑定 preset.resampling")
        XCTAssertTrue(text.contains("ForEach(ExportResampling.allCases"),
                      "菜单项必须遍历 ExportResampling.allCases")
        XCTAssertTrue(text.contains(".accessibilityIdentifier(\"export.resampling\")"),
                      "重采样控件必须带 accessibilityIdentifier")
        XCTAssertTrue(text.contains(".exportControlFont(\"export.resampling\", kind: .picker)"),
                      "重采样控件必须走 12 pt picker 字体")

        sheet.preset.resampling = .lanczos3
        pump(hosted: hosted.host)
        XCTAssertEqual(sheet.preset.resampling, .lanczos3, "写入预设值")
        XCTAssertNotNil(descendants(of: hosted.host)
            .compactMap { $0 as? ExportControlFontProbe }
            .first { $0.rowID == "export.resampling" && $0.kind == .picker })
        print("645 resampling · font probe \(fontProbe.rowID) \(fontProbe.kind.rawValue) "
              + "\(fontProbe.pointSize) pt · preset=\(sheet.preset.resampling.rawValue)")
    }

    // MARK: - 2. 三滑杆的范围、默认值与禁用

    func testSharpeningSlidersArePresentWithExpectedRangesAndDefaults() throws {
        let sheet = model()
        let hosted = try host(model: sheet, expanded: true)

        let rows = ["export.sharpening.amount", "export.sharpening.radius",
                    "export.sharpening.masking"]
        for id in rows {
            XCTAssertTrue(hasSliderProbe(.slider, id, in: hosted.host), "\(id) 没有滑杆")
            XCTAssertTrue(hasSliderProbe(.number, id, in: hosted.host), "\(id) 没有数值框")
            XCTAssertTrue(gridProbes(.row, in: hosted.host).contains { $0.rowID == id },
                          "\(id) 行必须渲染")
        }
        XCTAssertTrue(hasSliderProbe(.unit, "export.sharpening.amount", in: hosted.host))
        XCTAssertTrue(hasSliderProbe(.unit, "export.sharpening.radius", in: hosted.host))
        XCTAssertTrue(hasSliderProbe(.unit, "export.sharpening.masking", in: hosted.host))

        let sharpening = sheet.preset.outputSharpening
        XCTAssertEqual(sharpening.amount, 0, accuracy: 1e-12, "默认锐化数额 0")
        XCTAssertEqual(sharpening.radius, 1.0, accuracy: 1e-12, "默认锐化半径 1.0")
        XCTAssertEqual(sharpening.masking, 0, accuracy: 1e-12, "默认锐化遮罩 0")

        let amount = try numberField("export.sharpening.amount", in: hosted.host)
        let radius = try numberField("export.sharpening.radius", in: hosted.host)
        let masking = try numberField("export.sharpening.masking", in: hosted.host)
        XCTAssertEqual(amount.stringValue, "0", "数额默认显示 0")
        XCTAssertEqual(radius.stringValue, "1.0", "半径默认显示 1.0")
        XCTAssertEqual(masking.stringValue, "0", "遮罩默认显示 0")

        // amount = 0 时 radius / masking 禁用；amount > 0 后恢复可用。
        XCTAssertFalse(radius.isEnabled, "amount=0 时半径控件应禁用")
        XCTAssertFalse(masking.isEnabled, "amount=0 时遮罩控件应禁用")

        sheet.preset.outputSharpening.amount = 50
        pump(hosted: hosted.host)
        XCTAssertTrue(radius.isEnabled, "amount>0 时半径控件应可用")
        XCTAssertTrue(masking.isEnabled, "amount>0 时遮罩控件应可用")

        let text = try sourceText()
        XCTAssertTrue(text.contains("range: 0 ... 150"), "数额范围 0…150")
        XCTAssertTrue(text.contains("range: 0.5 ... 3.0"), "半径范围 0.5…3.0")
        XCTAssertTrue(text.contains("range: 0 ... 100"), "遮罩范围 0…100")
        XCTAssertTrue(text.contains("format: \"%.1f\""), "半径一位小数格式")
        XCTAssertTrue(text.contains("model.preset.outputSharpening.amount > 0"),
                      "半径 / 遮罩的启用条件挂在 amount > 0 上")
    }

    // MARK: - 3. 写入路径的 clamp / quantize

    func testSharpeningSliderClampAndQuantize() throws {
        let sheet = model()
        let hosted = try host(model: sheet, expanded: true)

        let amount = try numberField("export.sharpening.amount", in: hosted.host)
        try type("200", into: amount, in: hosted)
        XCTAssertEqual(sheet.preset.outputSharpening.amount, 150, accuracy: 1e-12,
                       "200 钳到 150")
        try type("-5", into: amount, in: hosted)
        XCTAssertEqual(sheet.preset.outputSharpening.amount, 0, accuracy: 1e-12,
                       "-5 钳到 0")

        // 先让 amount > 0，半径 / 遮罩才可编辑。
        try type("40", into: amount, in: hosted)
        XCTAssertEqual(sheet.preset.outputSharpening.amount, 40, accuracy: 1e-12)

        let radius = try numberField("export.sharpening.radius", in: hosted.host)
        try type("5.0", into: radius, in: hosted)
        XCTAssertEqual(sheet.preset.outputSharpening.radius, 3.0, accuracy: 1e-12,
                       "5.0 钳到 3.0")
        XCTAssertEqual(radius.stringValue, "3.0", "半径显示一位小数")

        try type("0.2", into: radius, in: hosted)
        XCTAssertEqual(sheet.preset.outputSharpening.radius, 0.5, accuracy: 1e-12,
                       "0.2 钳到 0.5")
        XCTAssertEqual(radius.stringValue, "0.5", "半径显示一位小数")

        // 两位输入按写入闭包量化到一位小数（走 exportSliderRow 的写入闭包）。
        try type("2.34", into: radius, in: hosted)
        XCTAssertEqual(sheet.preset.outputSharpening.radius, 2.3, accuracy: 1e-12,
                       "2.34 量化到 2.3")
        XCTAssertEqual(radius.stringValue, "2.3", "量化后显示一位小数")

        let masking = try numberField("export.sharpening.masking", in: hosted.host)
        try type("-3", into: masking, in: hosted)
        XCTAssertEqual(sheet.preset.outputSharpening.masking, 0, accuracy: 1e-12,
                       "-3 钳到 0")
        try type("130", into: masking, in: hosted)
        XCTAssertEqual(sheet.preset.outputSharpening.masking, 100, accuracy: 1e-12,
                       "130 钳到 100")
    }

    // MARK: - 4. 首屏常驻行仍是 6 行

    func testResidentRowsStillSix() throws {
        let sheet = model()
        let hosted = try host(model: sheet, expanded: false)

        let rows = gridProbes(.row, in: hosted.host)
        XCTAssertEqual(rows.count, 6, "默认折叠时首屏仍是 6 个常驻行")
        XCTAssertFalse(rows.contains { $0.rowID == "export.resampling" },
                       "重采样只在展开「导出后」后出现")
        XCTAssertFalse(rows.contains { $0.rowID.hasPrefix("export.sharpening.") },
                       "锐化控件只在展开「导出后」后出现")
    }
}
