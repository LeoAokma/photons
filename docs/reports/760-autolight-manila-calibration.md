# 760 — 自动明暗（AutoLight）按 manila 库重标定：A / B 类的曝光锚点

**用户口径（2026-12-18）**：

> 「优化 photons 自动调整算法，以 manila 文件夹的照片为例，这些照片都是应用自动调整后，我觉得不合适再手动调整为合适。让算法主要针对我的调整优化」

## 0 数据与口径（已核实）

- 来源：`~/Documents/photons-demo.photonslibrary`，source root `manila`（`~/Desktop/manila`），59 张。
- 每张历史：`import → 全部自动 → 明暗/引导线/裁切`（2026-12-17 11:50–12:46 一轮）。
  - **3 张**（`L1040145/146/147`）只有 `粘贴设置`、没有「全部自动」快照 ⇒ 排除。
  - **56 张**有自动快照。其中 **15 张**最终 `明暗` 与「全部自动」逐字段相同（只改了引导线）＝他**接受**了自动结果；
    **41 张**改过明暗 ⇒ 目标 = 他的最终 `EditModel`。
- 复现：测试探针复刻 `AutoAdjustService.runAutoComposite`（黑电平取快照值 → 明暗 → 自动颜色，≤4 轮不动点），
  0.5 解码 + 256 网格（与 441/443 的标定口径相同）。与库里「全部自动」快照同字段的比例 39/56（其余为
  0.5 vs 1.0 解码在边界帧上的抖动，见 `ZZManilaProbeTests.swift`，local 未提交）。

## 1 基线（改动前，56 张 vs 他的成稿）

滑块平均绝对差（`final − auto`，逐字段）：

| 曝光 EV | 对比 | 高光 | 中间调 | 阴影 | 白色 | 黑色 |
|---|---|---|---|---|---|---|
| **0.61** | 3.93 | 11.63 | 6.46 | 14.27 | 6.08 | 3.19 |

按类的曝光平均 |ΔEV|：**A 0.686（12 张）· B 1.382（12 张）· C 0.278（32 张）**。

渲染统计差（|auto − final|，p* 为显示域 8bit）：p10 0.060 · **p50 0.095** · p90 0.083 · p95 0.062 ·
subjectP50 0.094 · clippedHDR **5.40 pp** · clippedBlack 0.25 pp。

诊断：

- **B 类（暗背景 + 亮主体）12/12 全被调过**、10 张是提 EV（+0.5…+2.9）：p95 锚只护住一小块亮背景，
  整帧被留暗（auto p50 显示中位 0.207 vs 他 0.390）。他的 B 类成稿 clippedHDR 中位 15.3 %（p90 24.9 %）。
- **A 类（高键）10/12 被提 EV**（+0.24…+2.12）：他允许天空/白墙大块过白（成稿 clippedHDR 中位 15 %）。
- **C 类**一半被改、一半接受，且改动方向不一（提 0.3–2.1 EV 的 5 张、降 0.2–1.2 EV 的 8 张、±0.1 的若干）
  ⇒ **C 类锚点不动**（1.1→0.94 会让 13 张他接受的照片各自多 0.2 EV 误差，得不偿失）。
- 其余滑块（高光/阴影/对比/白色/黑色）的改动方向不一致，且 `L1040144–147` 等是**粘贴设置**：
  这些「成稿滑块」是「在 auto 结果上叠加手改」的产物（例如 EV 提了却保留旧 auto 的白色 −82），
  不是独立最优点 ⇒ 本轮不据此改这些步骤的常数。

## 2 改动

1. `AutoLight.highKeyMinExposureEV = 1.8`：A 类 `needEV = max(log2(broadHighlightTarget / base.p95), 1.8)`。
   12 张 A 类扫描 `max(p95→1.1, F)`：F=1.6 → 0.392、**1.8 → 0.387**、2.0 → 0.408。
2. `AutoLight.darkBrightExposureP50 = 0.0734` + `darkBrightMinExposureEV = 2.4`：
   B 类 `needEV = max(log2(0.0734 / base.p50), 2.4)`。扫描 `max(log2(X/p50), F)`：X=0.0734 为 p50 锚最优点
   （无 floor 0.359 / floor 2.0 0.308 / **2.4 0.268**）。
3. `classTargets(.darkBright).clippedHighCeiling` 0.025 → **0.20**（他的 B 类成稿 clippedHDR 中位 15.3 %、
   p90 24.9 %；2.5 % 会把刚抬起来的 EV 在 ②b/③ 里压回去）。A 0.30 / C 0.03 不动。
4. **分类仍用临时曝光（旧 p95 锚）的类别，之后不再重分类**：`classify` 的 A 类判据是
   `afterExposure.clippedHDR ≥ 10 %`，按类抬 EV 本身会制造过白 ⇒ 重分类把 B 越级成 A
   （未修正前实测 A 12→19、B 12→5 张，且高光/中间调/白色全崩）。
5. 反向门：`Gates.ignoresClassExposureAnchor`（打开后 A / B 退回 p95 锚，旧口径）。

## 3 结果（同一探针重跑，56 张）

| | 基线 | 改动后 |
|---|---|---|
| 曝光平均 \|ΔEV\|（整体） | 0.61 | **0.33** |
| A 类（12） | 0.686 | **0.389** |
| B 类（12） | 1.382 | **0.365** |
| C 类（32） | 0.278 | 0.291（不动） |
| 渲染 p50 显示平均 \|Δ\| | 0.095 | **0.059** |
| 渲染 p90 / p95 | 0.083 / 0.062 | **0.053 / 0.047** |
| subjectP50 | 0.094 | **0.058** |
| clippedHDR 平均 \|Δ\| | 5.40 pp | **2.57 pp** |

已知残差（未强行拟合，见 §1）：A 类 `L1040153` 仍差 +1.56 EV、`L1040164` +0.34；B 类 `L1040185` +1.12、
`L1040178` +0.71；C 类完全没动（`L1040172` +1.93、`L1040135` −1.17 等 13 张的差保持原样）。
滑块层面的 `whites` / `midtones` 差变大（用户保留了旧 auto 的中间调/白色设定，是历史叠加，不是最优）：
`whites` 6.08→17.10、`midtones` 6.46→17.75；渲染统计与曝光都变好了。

## 4 验收 / 测试

```bash
cd ~/photons-wt/autotune
swift test --filter "AutoLight|LightCard"
PHOTONS_CALIBRATE_MANILA=1 swift test --filter "AutoLightManila1218Tests/testCalibrateManila1218"
```

- 新增 `Tests/PhotonsCoreTests/AutoLightManila1218Tests.swift`：按类锚点纯函数、反向门、B 削顶门 0.20、
  A / B 合成网格整计划（A 地板 +1.8；B 用 p50 锚）、真库标定（默认 `XCTSkip`，env 门控）。
- 既有测试改动（都是口径迁移，不是放宽）：
  - `AutoLightSubject441Tests.Model`：三档 ×1/4（`sky 1.0→0.25 / body 0.28→0.07 / dark 0.01→0.0025`），
    让 A① 网格的 as-shot p95 从 1.0 变 0.25（p95 锚 +2.14 EV 在 1.8 地板之上，A① 场景不变）。
  - `AutoLightTests.testExposureIsTheLogOfThePicturesOwnP95`：baseP95 ∈ {0.08, 0.15}（只取 C 类；
    0.30/0.45 的合成帧是高键，走 A 类地板）。
  - `AutoLightLowSignal443Tests.testA4…`：`exposureCapped` / `needEVBeforeCap` 改用 plan 自己报的类别
    (`plan.report.frameClass`) 调 `exposureDecision` 比对。
- `AutoLightManila1218Tests/testCalibrateManila1218` 实测（56 帧，env 门控那一条）：
  `EV mean|Δ| all 0.330 · A(11) 0.283 · B(13) 0.448 · C(32) 0.298 · p50 display 0.059`
  （类别计数与探针的 12/12/32 差 1 张是单轮 plan vs 含颜色迭代的 composite 的边界帧）。
- 已知基线红（改动前 main 就有，与数据源从 austria/boston 换成 manila 有关）：
  `AutoLightLowSignal443Tests.testA2…`（低信号帧只有 3 张可用）、
  `AutoLightSubject441Tests.testGate8b…` / `testGate8d…`（按文件名找 austria 帧，库里已没有）。
