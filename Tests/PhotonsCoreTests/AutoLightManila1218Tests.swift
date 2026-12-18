import XCTest
import Metal
@testable import PhotonsCore

/// **1218 — Manila 标定：曝光按类的锚点。**
///
/// 数据源：`~/Documents/photons-demo.photonslibrary` 里 `manila` 这组 59 张（用户 2026-12-17
/// 逐张点了「全部自动」后手改成成稿；3 张是「粘贴设置」、没有自动快照，不参与）。标定目标 = 他
/// 最终的 明暗。结论：A / B 两类的曝光锚点与 C 类不同（见 `AutoLight.highKeyMinExposureEV` /
/// `darkBrightExposureP50` / `darkBrightMinExposureEV`）。
///
/// 本文件只放纯函数的标定断言 + 两条合成网格的整计划断言；真库标定（读库、渲染 59 张）在
/// `testCalibrateManila1218`，默认跳过，设 `PHOTONS_CALIBRATE_MANILA=1` 才跑。
final class AutoLightManila1218Tests: XCTestCase {

    private func metrics(_ values: [Float], width: Int, height: Int) -> AutoLight.Metrics {
        AutoLight.Sample(width: width, height: height, luma: values).metrics()
    }

    /// 合成 base：暗背景（`p50 = dark`）+ 亮部（`p95 = bright`）。
    private func base(p50 dark: Float, p95 bright: Float) -> AutoLight.Metrics {
        let w = 200, h = 100
        var luma = [Float](repeating: dark, count: w * h)
        // 顶部 10 % 放亮部 ⇒ p95 = bright；其余保持 dark ⇒ p50 = dark。
        for i in (w * h * 9 / 10) ..< (w * h) { luma[i] = bright }
        return metrics(luma, width: w, height: h)
    }

    // MARK: - 按类锚点（纯函数）

    func testClassExposureAnchors() {
        // A 类：p95 锚点低于地板时取地板 +1.8 EV。
        let aBright = base(p50: 0.06, p95: 0.60)   // log2(1.1/0.6) = 0.87 < 1.8
        let a = AutoLight.exposureDecision(base: aBright, gates: .init(), frameClass: .highKey)
        XCTAssertEqual(a.exposure, AutoLight.highKeyMinExposureEV, accuracy: 1e-9,
                       "A 类 p95 锚 0.87 EV 在地板 1.8 以下 ⇒ 取 1.8")
        XCTAssertEqual(a.needEV, AutoLight.highKeyMinExposureEV, accuracy: 1e-9,
                       "needEV 记的是含按类地板的步骤 1 请求量")

        // A 类：p95 很低时 p95 锚在地板之上 ⇒ 不封顶。
        let aDark = base(p50: 0.02, p95: 0.20)     // log2(1.1/0.2) = 2.46 > 1.8
        let a2 = AutoLight.exposureDecision(base: aDark, gates: .init(), frameClass: .highKey)
        XCTAssertEqual(a2.exposure, 2.46, accuracy: 0.02,
                       "A 类 p95 锚 2.46 EV 在地板以上 ⇒ 走锚点")

        // B 类：整帧 p50 → 0.0734，且至少 +2.4 EV。
        let bFlat = base(p50: 0.02, p95: 0.50)     // log2(0.0734/0.02) = 1.88 < 2.4
        let b = AutoLight.exposureDecision(base: bFlat, gates: .init(), frameClass: .darkBright)
        XCTAssertEqual(b.exposure, AutoLight.darkBrightMinExposureEV, accuracy: 1e-9,
                       "B 类 p50 锚 1.88 EV 在地板 2.4 以下 ⇒ 取 2.4")
        let bDark = base(p50: 0.005, p95: 0.50)    // log2(0.0734/0.005) = 3.88 > 2.4
        let b2 = AutoLight.exposureDecision(base: bDark, gates: .init(), frameClass: .darkBright)
        XCTAssertEqual(b2.exposure, 3.88, accuracy: 0.02,
                       "B 类 p50 锚 3.88 EV 在地板以上 ⇒ 走 p50 锚")

        // C 类（与 nil / 未分类）仍是 p95 → broadHighlightTarget (1.1)。
        let c = AutoLight.exposureDecision(base: aBright, gates: .init(), frameClass: .standard)
        XCTAssertEqual(c.exposure, AutoLight.snapExposure(log2(AutoLight.broadHighlightTarget / 0.6)),
                       accuracy: 1e-9, "C 类的 p95 锚不变")
        let nilClass = AutoLight.exposureDecision(base: aBright, gates: .init())
        XCTAssertEqual(nilClass.exposure, c.exposure, "frameClass = nil 就是 C 类口径")
    }

    /// **⑧ 反向门**：`ignoresClassExposureAnchor` 打开后 A / B 都退回 C 的 p95 锚（旧口径）。
    func testReverseGateIgnoresClassExposureAnchor() {
        var gates = AutoLight.Gates()
        gates.ignoresClassExposureAnchor = true
        let m = base(p50: 0.06, p95: 0.60)
        let legacy = AutoLight.snapExposure(log2(AutoLight.broadHighlightTarget / 0.6))
        for cls in [AutoLight.FrameClass.highKey, .darkBright, .standard] {
            let d = AutoLight.exposureDecision(base: m, gates: gates, frameClass: cls)
            XCTAssertEqual(d.exposure, legacy, accuracy: 1e-9,
                           "⑧：打开门后 \\(cls.rawValue) 类退回 p95 锚")
        }
        XCTAssertFalse(AutoLight.Gates().ignoresClassExposureAnchor, "生产恒 false")
    }

    func testDarkBrightClipCeilingIsTheManilaOne() {
        XCTAssertEqual(AutoLight.classTargets(.darkBright).clippedHighCeiling, 0.20, accuracy: 1e-12,
                       "B 类的削顶门按 manila 成稿放宽到 0.20（中位 15.3 % / p90 24.9 %）")
        XCTAssertEqual(AutoLight.classTargets(.highKey).clippedHighCeiling, 0.30,
                       "A 类削顶门不变（0.30）")
        XCTAssertEqual(AutoLight.classTargets(.standard).clippedHighCeiling, 0.03,
                       "C 类削顶门不变（0.03）")
    }

    // MARK: - 整计划（合成网格）

    /// 高键网格：90 % 0.02 + 10 % 0.9。旧锚点给 +0.29 EV；A 类地板必须把它抬到 +1.8，且
    /// 分类仍是 A 类（曝光后 10 % 天空过白）。
    func testHighKeyPlanLiftsLoweredExposureToTheFloor() throws {
        let w = 100, h = 100, n = w * h
        var luma = [Float](repeating: 0.02, count: n)
        for i in (n * 9 / 10) ..< n { luma[i] = 0.9 }
        func sample(_ edit: EditModel) -> AutoLight.Sample {
            let gain = pow(2.0, edit.light.exposure)
            let mid = 1 + edit.light.midtones / 100 * 21.0
            let shadow = 1 + edit.light.shadows / 100 * 21.0
            var out = luma
            for i in 0 ..< (n * 9 / 10) { out[i] = Float(Double(luma[i]) * gain * mid * shadow) }
            for i in (n * 9 / 10) ..< n { out[i] = Float(Double(luma[i]) * gain) }
            return AutoLight.Sample(width: w, height: h, luma: out)
        }
        let plan = try AutoLight.plan(for: EditModel.neutral, lossAtDepth: { _ in 0 }) { sample($0) }
        XCTAssertEqual(plan.report.frameClass, .highKey,
                       "10 % 天空在临时曝光（+0.29 EV）后过白 ⇒ A 类")
        XCTAssertEqual(plan.exposure, AutoLight.highKeyMinExposureEV, accuracy: 1e-9,
                       "A 类地板 +1.8 EV")
        XCTAssertEqual(plan.report.clippedHighCeiling, 0.30, "A 类削顶门 0.30")

        var gates = AutoLight.Gates()
        gates.ignoresClassExposureAnchor = true
        let gated = try AutoLight.plan(for: EditModel.neutral, gates: gates, lossAtDepth: { _ in 0 }) { sample($0) }
        XCTAssertLessThan(gated.exposure, AutoLight.highKeyMinExposureEV,
                          "⑧：关掉按类锚点后 A 类退回旧 p95 锚（< 1.8）")
    }

    /// B 类网格：80 % 0.01（暗背景）+ 20 % 从 0.10 到 0.28 的亮部斜坡。临时曝光（p95 锚
    /// ≈ +2.0 EV）后：暗背景 0.04 < darkCut、亮部大多 > brightCut、过白 < 10 % ⇒ 判 B 类；
    /// 之后 p50 锚给 log2(0.0734/0.01) = 2.87 EV（> 2.4 地板）且不制造 screen 削顶。
    func testDarkBrightPlanUsesTheMedianAnchor() throws {
        let w = 100, h = 100, n = w * h
        var luma = [Float](repeating: 0.01, count: n)
        let brightStart = n * 8 / 10
        for i in brightStart ..< n {
            let t = Double(i - brightStart) / Double(n - brightStart - 1)
            luma[i] = Float(0.10 + 0.18 * t)
        }
        func sample(_ edit: EditModel) -> AutoLight.Sample {
            let gain = pow(2.0, edit.light.exposure)
            let mid = 1 + edit.light.midtones / 100 * 21.0
            var out = luma
            for i in 0 ..< brightStart { out[i] = Float(Double(luma[i]) * gain * mid) }
            for i in brightStart ..< n { out[i] = Float(Double(luma[i]) * gain) }
            return AutoLight.Sample(width: w, height: h, luma: out)
        }
        let plan = try AutoLight.plan(for: EditModel.neutral, lossAtDepth: { _ in 0 }) { sample($0) }
        XCTAssertEqual(plan.report.frameClass, .darkBright, "暗背景 + 亮主体 ⇒ B 类")
        XCTAssertEqual(plan.exposure,
                       AutoLight.snapExposure(log2(AutoLight.darkBrightExposureP50 / 0.01)),
                       accuracy: 0.02, "B 类曝光 = log2(0.0734 / base p50)")
        XCTAssertGreaterThanOrEqual(plan.exposure, AutoLight.darkBrightMinExposureEV)
        XCTAssertEqual(plan.report.clippedHighCeiling, 0.20, "B 类削顶门 0.20")
        XCTAssertEqual(plan.shadows, 0, "B 类不许提阴影（不变）")
    }

    // MARK: - 真库标定（默认跳过）

    private struct ManilaRow {
        let file: String
        let root: String
        let storedAuto: [String: Double]
        let final: EditModel
        let first: EditModel
    }

    private func manilaRows() throws -> [ManilaRow] {
        let library = NSString(string: "~/Documents/photons-demo.photonslibrary/library.db").expandingTildeInPath
        let sql = """
        SELECT a.filename, s.path_hint, a.develop_json,
          (SELECT h.develop_json FROM asset_history h WHERE h.asset_id=a.id AND h.label='全部自动' ORDER BY h.seq LIMIT 1),
          (SELECT h.develop_json FROM asset_history h WHERE h.asset_id=a.id ORDER BY h.seq LIMIT 1)
        FROM assets a JOIN source_roots s ON s.id=a.source_root_id
        WHERE s.display_name='manila' ORDER BY a.filename;
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [library, sql]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let dec = JSONDecoder()
        var out: [ManilaRow] = []
        for line in (String(data: data, encoding: .utf8) ?? "").split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 4, omittingEmptySubsequences: false)
            guard parts.count == 5, let fd = String(parts[2]).data(using: .utf8),
                  let fin = try? dec.decode(EditModel.self, from: fd),
                  let ff = String(parts[4]).data(using: .utf8),
                  let first = try? dec.decode(EditModel.self, from: ff) else { continue }
            guard !parts[3].isEmpty, let ad = String(parts[3]).data(using: .utf8),
                  let auto = try? dec.decode(EditModel.self, from: ad) else { continue }
            out.append(ManilaRow(file: String(parts[0]), root: String(parts[1]),
                                 storedAuto: ["exposure": auto.light.exposure,
                                              "blackOffset": auto.light.blackOffset],
                                 final: fin, first: first))
        }
        return out
    }

    /// 标定复核（默认跳过）：对 manila 56 张（有「全部自动」快照的）重跑当前算法，报 A / B / C
    /// 三类的曝光平均 |ΔEV| 与成稿统计差。判据是 1218 标定前的基线：整体 0.61 / A 0.69 / B 1.38；
    /// 标定后要求整体 ≤ 0.42、A ≤ 0.50、B ≤ 0.50。
    func testCalibrateManila1218() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_CALIBRATE_MANILA"] == "1" else {
            throw XCTSkip("set PHOTONS_CALIBRATE_MANILA=1 to re-run the manila calibration")
        }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let rows = try manilaRows()
        var evErr: [AutoLight.FrameClass: [Double]] = [:]
        var p50Err: [Double] = []
        var seen = 0
        for row in rows {
            let url = URL(fileURLWithPath: row.root).appendingPathComponent(row.file)
            guard FileManager.default.isReadableFile(atPath: url.path) else { continue }
            let image = try RAWDecoder().decode(url, options: DecodeOptions(scale: 0.5))
            let g = try RenderGraph(input: RenderInput(image: image, identity: "manila-1218-\(row.file)",
                                                       sourceURL: url))
            var start = row.first
            start.sharpen = SharpenGroup(amount: 0)
            // `runAutoComposite` 的第一步是黑电平（算法未改）；用库里「全部自动」快照记下的值，
            // 免得测试再跑一次测量解码。
            if let offset = row.storedAuto["blackOffset"] { start.light.blackOffset = offset }
            let plan = try AutoLight.plan(for: start) { try g.measureAutoLightSample($0) }
            let cls = plan.report.frameClass
            evErr[cls, default: []].append(abs(row.final.light.exposure - plan.exposure))
            let autoM = try g.measureAutoLightSample(plan.apply(to: start)).metrics()
            var finalDoc = row.final
            finalDoc.sharpen = SharpenGroup(amount: 0)
            let finM = try g.measureAutoLightSample(finalDoc).metrics()
            p50Err.append(abs(AutoLight.displayFromLinear(finM.p50)
                              - AutoLight.displayFromLinear(autoM.p50)))
            seen += 1
        }
        guard seen >= 50 else { throw XCTSkip("only \(seen) manila frames available") }
        let all = evErr.values.flatMap { $0 }
        func mean(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
        print(String(format: "MANILA1218 CAL · %d frames · EV mean|Δ| all %.3f · A(%.0f) %.3f · B(%.0f) %.3f · C(%.0f) %.3f · p50 display mean|Δ| %.3f",
                     seen, mean(all),
                     Double(evErr[.highKey]?.count ?? 0), mean(evErr[.highKey] ?? []),
                     Double(evErr[.darkBright]?.count ?? 0), mean(evErr[.darkBright] ?? []),
                     Double(evErr[.standard]?.count ?? 0), mean(evErr[.standard] ?? []),
                     mean(p50Err)))
        XCTAssertLessThanOrEqual(mean(all), 0.42, "Manila 整体曝光平均 |ΔEV| 应 ≤ 0.42（基线 0.61）")
        XCTAssertLessThanOrEqual(mean(evErr[.highKey] ?? []), 0.50, "A 类 ≤ 0.50（基线 0.69）")
        XCTAssertLessThanOrEqual(mean(evErr[.darkBright] ?? []), 0.50, "B 类 ≤ 0.50（基线 1.38）")
        XCTAssertLessThanOrEqual(mean(p50Err), 0.07, "成稿 p50 显示域平均 |Δ| 应 ≤ 0.07（基线 0.095）")
    }
}
