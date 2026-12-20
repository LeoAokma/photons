import XCTest
import AppKit
import SwiftUI
import PhotonsCatalog
import PhotonsCore
@testable import PhotonsUI

/// Effects now owns only Dehaze. Grain belongs to Film Simulation.
@MainActor
final class EffectsCardTests: XCTestCase {

    private static let panelHeight: CGFloat = 900
    /// 300 / 330 / 364 — the three widths the acceptance names (244 is the hard minimum, 364 the
    /// widest drag; `WorkspaceLayout.inspectorWidthMax` is 364).
    private static let widths: [CGFloat] = [300, 330, 364]

    // MARK: - 1. 卡片清单与位置

    func testTheEffectsCardIsTheLastCardOfTheAdjustWorkspace() throws {
        let titles = InspectorView.cardTitles(in: .adjust)
        XCTAssertTrue(titles.contains("效果"), "调整工作区必须有「效果」卡（\(titles)）")

        let sections = InspectorView.sections(in: .adjust)
        let curve = try XCTUnwrap(sections.firstIndex(of: .curve))
        let develop = try XCTUnwrap(sections.firstIndex(of: .detail))
        let correction = try XCTUnwrap(sections.firstIndex(of: .correction))
        let detailFX = try XCTUnwrap(sections.firstIndex(of: .detailFX))
        let effects = try XCTUnwrap(sections.firstIndex(of: .effects))
        // 曲线 sits above 开发 (2026-10-28, user); 096/164 put 校正 between 开发 and the new 细节
        // card, and 效果 is the last editing card. 081's only change here is that 预设 is gone.
        XCTAssertEqual(develop, curve + 1, "曲线在开发之上")
        XCTAssertEqual(correction, develop + 1, "校正在开发之下")
        XCTAssertEqual(detailFX, correction + 1, "细节紧跟在校正之后")
        XCTAssertEqual(effects, detailFX + 1, "效果紧跟在细节之后")
        // 081 (2026-10-28): 预设 卡已删，所以 效果 就是调整工作区的最后一张卡。
        XCTAssertEqual(effects, sections.count - 1, "效果是调整工作区的最后一张卡（预设卡已删）")
        XCTAssertFalse(titles.contains("预设"), "预设 不再是卡片：它搬到了顶部菜单与复制对话框")

        XCTAssertEqual(InspectorView.effectsRows.map(\.title), ["去雾"])
        XCTAssertEqual(InspectorView.detailFXRows.map(\.title),
                       ["纹理", "清晰度", "去噪", "去彩噪"])
        // …and the three vignette rows are the 校正 card's second block, in linear-domain red.
        // 134 removed 圆度: the contour is circular by construction.
        XCTAssertEqual(InspectorView.correctionRows.map(\.title),
                       ["色差 R", "色差 B", "暗角", "暗角中点", "暗角羽化"])
        XCTAssertTrue(InspectorView.vignetteRows.allSatisfy { $0.shape == .linear },
                      "暗角在线性域，行必须是红色（.linear）")
        // 117: 去雾 is scene-linear (S1.9), so its row is red as well.
        XCTAssertEqual(InspectorView.effectsRows.first { $0.title == "去雾" }?.shape, .linear,
                       "去雾在线性域，行必须是红色（.linear）")
        XCTAssertEqual(InspectorView.vignetteRows.count, 3)
        XCTAssertEqual(InspectorView.detailFXRows.count, 4)
        XCTAssertEqual(InspectorView.effectsRows.count, 1)

        // Every row's travel is the kernel's own (a slider the shader cannot honour lies):
        XCTAssertEqual(InspectorView.vignetteRows.map(\.range),
                       [-100 ... 100, 0 ... 100, 0 ... 100])
        XCTAssertEqual(InspectorView.detailFXRows.map(\.range),
                       [-100 ... 100, -100 ... 100, 0 ... 100, 0 ... 100])
        XCTAssertEqual(InspectorView.effectsRows.map(\.range), [-100 ... 100])

        let panel = try host(width: 330)
        defer { panel.window.contentView = nil }
        try waitFor(panel) { $0.cards.cardIDs.contains("effects") }
        XCTAssertTrue(panel.cards.cardIDs.contains("effects"),
                      "渲染出来的卡片里没有 effects（\(panel.cards.cardIDs)）")
        // The probe's row count is the table's, so the card cannot draw a ninth row or drop one.
        XCTAssertEqual(panel.rowFrames.count, InspectorView.effectsRows.count,
                       "画出来的行数 \(panel.rowFrames.count) ≠ 表里的 \(InspectorView.effectsRows.count)")
        print("EFFECTS CARD · \(panel.cards.cardIDs)")
    }

    /// 121 — 校正 卡右对齐说明：文件自带校正（DNG 的 WarpRectilinear / 松下 RW2 的 0x0119）时，
    /// 无论由 Apple 的解码器应用还是由我们的 S0 warp 应用，卡片都要说明「已自动应用配置文件」。
    func testTheCorrectionCardSaysWhenTheProfileWasAppliedForYou() throws {
        let raw = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"]
            ?? NSString(string: "~/Desktop/test/L1030433.dng").expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: raw.path) else {
            throw XCTSkip("no test RAW at \(raw.path)")
        }
        // Our test body carries a WarpRectilinear opcode, so it is the "applied for you" case.
        let profile = try XCTUnwrap(LensProfile.read(from: raw))
        XCTAssertFalse(profile.planes.isEmpty)
        XCTAssertEqual(InspectorView.autoProfileNote(for: raw), "已自动应用配置文件")

        // A file that carries no preview/opcodes says nothing at all.
        let plain = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("plain-\(UUID().uuidString).dng")
        try Data("not a raw".utf8).write(to: plain)
        addTeardownBlock { try? FileManager.default.removeItem(at: plain) }
        XCTAssertNil(InspectorView.autoProfileNote(for: plain))
        XCTAssertNil(InspectorView.autoProfileNote(for: nil))
    }

    // MARK: - 2. 三宽不截断

    /// Every row inside the card, in order, not overlapping, and wide enough for its own label plus a
    /// number field.
    func testAllRowsFitAtThreeHundredThreeThirtyAndThreeSixtyFour() throws {
        // The widest label, measured at the panel's own label font — this is the constraint the narrow
        // width has to survive. 70 pt is what the row gives its readout (a 3-digit number at 10 pt
        // monospaced plus the 4–6 pt gap the row's `headSpacing` asks for).
        let widest = InspectorView.effectsRows
            .map { ($0.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10,
                                                                                       weight: .medium)]).width }
            .max() ?? 0

        var report: [String] = []
        for width in Self.widths {
            let panel = try host(width: width)
            defer { panel.window.contentView = nil }
            try waitFor(panel) { $0.cards.cardIDs.contains("effects") }

            let card = try XCTUnwrap(panel.cardFrame, "\(Int(width)) pt：没有卡片 frame")
            XCTAssertGreaterThan(card.width, width - 24 - 2, "卡片比面板窄太多（\(card.width)）")
            let rows = InspectorView.effectsRows.compactMap { row in
                panel.rowFrame(row.title).map { (row.title, $0) }
            }
            XCTAssertEqual(rows.count, InspectorView.effectsRows.count,
                           "\(Int(width)) pt：只画出了 \(rows.map(\.0))")

            for (title, frame) in rows {
                XCTAssertGreaterThan(frame.width, 60, "\(Int(width)) pt：「\(title)」只剩 \(frame.width) pt")
                XCTAssertGreaterThanOrEqual(frame.minX, card.minX - 0.5,
                                            "\(Int(width)) pt：「\(title)」出了卡片左边")
                XCTAssertLessThanOrEqual(frame.maxX, card.maxX + 0.5,
                                         "\(Int(width)) pt：「\(title)」出了卡片右边（\(frame.maxX) > \(card.maxX)）")
                XCTAssertLessThan(titleWidth(title) + 70, frame.width,
                                  "\(Int(width)) pt：「\(title)」的标签+数字装不进 \(frame.width) pt")
            }

            // No overlap, and the block is contiguous inside the card.
            let ordered = rows.sorted { $0.1.minY < $1.1.minY }
            for (a, b) in zip(ordered, ordered.dropFirst()) {
                XCTAssertLessThanOrEqual(a.1.maxY, b.1.minY + 0.5,
                                         "\(Int(width)) pt：「\(a.0)」压住了「\(b.0)」")
            }
            let first = try XCTUnwrap(ordered.first?.1)
            let last = try XCTUnwrap(ordered.last?.1)
            XCTAssertGreaterThanOrEqual(first.minY, card.minY - 0.5, "\(Int(width)) pt：第一行出了卡片顶")
            XCTAssertLessThanOrEqual(last.maxY, card.maxY + 0.5, "\(Int(width)) pt：最后一行出了卡片底")
            XCTAssertGreaterThan(widest, 0)

            let frames = rows.map {
                String(format: "%@(%.1f×%.1f @%.1f,%.1f)", $0.0, $0.1.width, $0.1.height,
                       $0.1.minX, $0.1.minY)
            }.joined(separator: " ")
            report.append("\(Int(width)) pt · card \(String(format: "%.1f×%.1f", card.width, card.height)) · \(frames)")
            print("EFFECTS ROWS @\(Int(width)) · \(frames)")
        }
        // Anchor to the real panel geometry: at the default width the card content is 330 − 2·12 − 2·16.
        print("EFFECTS ROWS · widest label \(String(format: "%.1f", widest)) pt · " + report.joined(separator: " ‖ "))
    }

    private func titleWidth(_ title: String) -> CGFloat {
        (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10,
                                                                        weight: .medium)]).width
    }

    // MARK: - 3. 一根滑杆 = 一条历史

    /// The drag's own path, exactly as `SliderRow` calls it: write on every tick (`applyEdit`), commit
    /// once on release (`commitEdit`). Five ticks must be **one** entry, and ⌘Z must restore the number
    /// the drag started from.
    func testOneParameterOneHistoryEntryAndUndo() throws {
        let session = CatalogSession()
        session.loadEditForAnchor()
        let before = session.history.count
        let start = session.edit.effects.dehaze
        XCTAssertEqual(start, 0)

        // A drag from 0 to 40 in five ticks.
        for value in [8.0, 16, 24, 32, 40] {
            session.applyEdit { $0.effects.dehaze = value }
        }
        XCTAssertTrue(session.commitEdit(label: "去雾"), "一次拖动提交一条")
        XCTAssertEqual(session.history.count, before + 1, "五个 tick 只能是一条历史")
        XCTAssertEqual(session.edit.effects.dehaze, 40)
        XCTAssertEqual(session.history.currentSnapshot?.label, "去雾")

        XCTAssertTrue(session.undo(), "⌘Z 必须能撤回")
        XCTAssertEqual(session.edit.effects.dehaze, start, "⌘Z 回到拖动前")
        print("HISTORY · 5 ticks → +1 条（\(session.history.count - before)）· undo → "
              + "\(session.edit.effects.dehaze)")
    }

    // MARK: - 4. 整卡复位

    func testTheCardResetPutsEveryNumberBackInOneEntry() throws {
        let session = CatalogSession()
        session.loadEditForAnchor()
        let resets = PanelResets(session: session)

        session.applyEdit {
            $0.effects.vignetteAmount = -50
            $0.effects.vignetteMidpoint = 30
            $0.effects.grain = 40
            $0.effects.grainSize = 80
            $0.effects.grainRoughness = 20
            $0.effects.grainSeed = 12
            $0.effects.texture = 55
            $0.effects.clarity = -60
            $0.effects.nonBayerLuminanceNR = 30
            $0.effects.nonBayerColorNR = 20
            $0.effects.dehaze = 70
        }
        XCTAssertTrue(session.commitEdit(label: "拖动"))
        let before = session.history.count

        XCTAssertTrue(resets.group(.effects), "整卡复位必须真的写了一次")
        XCTAssertEqual(session.edit.effects.grainSize, 80, "保留旧版字段")
        XCTAssertEqual(session.edit.effects.grainRoughness, 20, "保留旧版字段")
        // 116/164: the three 暗角 numbers are 校正's, and 纹理/清晰度/去噪 are 细节's, so this
        // card's double-click must **not** reach them (the 122 rule: a card resets its own sliders
        // and nobody else's).
        XCTAssertEqual(session.edit.effects.vignetteAmount, -50, "暗角属于校正卡，效果卡的复位不该碰它")
        XCTAssertEqual(session.edit.effects.vignetteMidpoint, 30, "暗角中点也不该被效果卡复位")
        XCTAssertEqual(session.edit.effects.texture, 55, "纹理属于细节卡，效果卡的复位不该碰它")
        XCTAssertEqual(session.edit.effects.clarity, -60, "清晰度属于细节卡，效果卡的复位不该碰它")
        XCTAssertEqual(session.edit.effects.nonBayerLuminanceNR, 30, "去噪属于细节卡")
        XCTAssertEqual(session.edit.effects.nonBayerColorNR, 20, "去彩噪属于细节卡")
        XCTAssertEqual(session.edit.effects.dehaze, 0, "去雾回 0")
        XCTAssertEqual(session.history.count, before + 1, "整卡 = 一条历史")
        XCTAssertEqual(session.history.currentSnapshot?.label, "效果")

        // Still default → no snapshot at all (a double-click must not truncate redo).
        XCTAssertFalse(resets.group(.effects), "已经是默认就不许再写一条")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edit.effects.dehaze, 70)
        XCTAssertEqual(session.edit.effects.vignetteAmount, -50)
    }

    func testEffectRowsWriteTheDocument() throws {
        for (name, keyPath) in [("去雾", \EditModel.effects.dehaze)] {
            let session = CatalogSession()
            session.loadEditForAnchor()
            let before = session.history.count

            session.applyEdit { $0[keyPath: keyPath] = 10 }
            XCTAssertEqual(session.edit[keyPath: keyPath], 10,
                           "\(name) 写入必须落到文档上（applyEdit 不许短路）")
            XCTAssertTrue(session.commitEdit(label: name), "\(name) 必须产生一条历史")
            XCTAssertEqual(session.history.count, before + 1, "\(name) 应只多一行")

            // 负值同样要能写进去：去雾的行程是 −100…100（文档层不做行程裁切）。
            session.applyEdit { $0[keyPath: keyPath] = -35 }
            XCTAssertEqual(session.edit[keyPath: keyPath], -35, "\(name) 的负向也必须落地")
        }
    }

    func testOneRowsResetUsesItsOwnDefault() throws {
        let session = CatalogSession()
        session.loadEditForAnchor()
        let resets = PanelResets(session: session)

        session.applyEdit { $0.effects.dehaze = 90 }
        XCTAssertTrue(session.commitEdit(label: "拖动"))
        let before = session.history.count

        XCTAssertTrue(resets.field(\.effects.dehaze, label: "去雾"))
        XCTAssertEqual(session.edit.effects.dehaze, 0)
        XCTAssertEqual(session.history.count, before + 1)
        XCTAssertFalse(resets.field(\.effects.dehaze, label: "去雾"),
                       "已经在默认值上就不再写")
    }

    // MARK: - 5. 接线（规格表，不是源码字符串）

    /// The card gets its reset and its rows from the **same** `PanelCardSpec`. Moving a row to another
    /// card's spec is the only edit: this test holds that the effects card's scope is exactly the
    /// 去雾 table, and that no row is drawn outside a spec.
    func testTheCardIsWiredThroughThePanelOneRowSpec() {
        let spec = InspectorView.PanelCardSpec.effectsCard
        XCTAssertEqual(spec.section, .effects)
        XCTAssertEqual(spec.group, .effects)
        XCTAssertEqual(spec.rows.map(\.title), InspectorView.effectsRows.map(\.title),
                       "效果卡画的正是 `effectsRows`")
        XCTAssertEqual(spec.blocks.map(\.group), [.dehaze])
        XCTAssertTrue(spec.rows.allSatisfy { spec.rowStyle(for: $0) == .effects },
                      "每一行都由这张卡的 spec 决定样式（含 frame probe）")
        XCTAssertFalse(spec.rows.contains { $0.title == "暗角" },
                       "暗角属于校正卡；效果卡的复位范围里不应出现它")
        XCTAssertFalse(spec.rows.contains { $0.title == "纹理" },
                       "纹理属于细节卡；效果卡的复位范围里不应出现它")
        XCTAssertEqual(spec.accessibilityPrefix(for: spec.rows[0]), "inspector.effects")
    }

    // MARK: - host

    private struct Panel {
        let host: NSHostingView<InspectorView>
        let window: NSWindow
        let state: InspectorWorkspaceState
        let cards: InspectorCardsProbe
        let probes: [EffectsRowProbe]

        /// Every probe except the card's own — the eight rows, in draw order (the tree's order is the
        /// `VStack`'s, which is why the frames are sorted by y where an order matters).
        var rowFrames: [(String, CGRect)] {
            probes.filter { $0.rowID != EffectsRowProbe.cardID }
                .map { ($0.rowID, $0.convert($0.bounds, to: host)) }
        }

        func rowFrame(_ id: String) -> CGRect? {
            rowFrames.first { $0.0 == id }?.1
        }

        /// The card's own frame — probed by `effectsCard`'s background.
        var cardFrame: CGRect? {
            probes.first { $0.rowID == EffectsRowProbe.cardID }
                .map { $0.convert($0.bounds, to: host) }
        }
    }

    private func host(width: CGFloat) throws -> Panel {
        _ = NSApplication.shared
        let session = CatalogSession()
        let state = InspectorWorkspaceState(.adjust)
        let host = NSHostingView(rootView: InspectorView(session: session, workspaces: state))
        host.frame = NSRect(x: 0, y: 0, width: width, height: Self.panelHeight)
        let window = TestWindows.make(contentRect: host.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        let cards = try XCTUnwrap(Self.find(InspectorCardsProbe.self, in: host), "卡片探针不在树上")
        return Panel(host: host, window: window, state: state, cards: cards,
                     probes: Self.all(EffectsRowProbe.self, in: host))
    }

    @discardableResult
    private func waitFor(_ panel: Panel, until predicate: (Panel) -> Bool) throws -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            panel.host.layoutSubtreeIfNeeded()
            if predicate(panel) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        panel.host.layoutSubtreeIfNeeded()
        return predicate(panel)
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let hit = view as? T { return hit }
        for sub in view.subviews {
            if let hit = find(type, in: sub) { return hit }
        }
        return nil
    }

    private static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var found: [T] = []
        if let hit = view as? T { found.append(hit) }
        for sub in view.subviews { found += all(type, in: sub) }
        return found
    }
}
