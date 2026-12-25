# 普通照片导出修复的两份上游 PR

用户指定将 HEIF 10 位编码和百分比缩放两项修复分别提交到 `chemharuka/photons:main`。两份 PR 各使用从上游 `6cae8075` 建立的独立分支，均可单独合并和回退。个人分支的原始实现与验证在[普通照片和切片导出记录](heif-photo-slices.md)，[双端构建 7](testflight-045-7.md)使用个人分支的源码。上游 PR 不含切片、拼接、分发配置或本记录。

| 编号 | 个人分支源提交 | 上游适配提交 | 个人仓库分支 | 上游 PR |
| --- | --- | --- | --- | --- |
| PR7-01 | `78c6c21d` | [769c3165](https://github.com/LeoAokma/photons/commit/769c3165264098b2f784be14f9301971a5b7017d) | `codex/fix-apple-heif-10bit` | [#11](https://github.com/chemharuka/photons/pull/11) |
| PR7-02 | `eb94ebc9` | [1a7c1bcd](https://github.com/LeoAokma/photons/commit/1a7c1bcd58d8d6dec6af24ec2d617dabbad4c04e) | `codex/fix-export-percent-once` | [#12](https://github.com/chemharuka/photons/pull/12) |
| PR7-03 | PR7-01、PR7-02 | 本记录所在提交 | `codex/storekit-basic-omni` | 仅记录上述交付 |

## PR7-01　带 Apple 增益图的 HEIC 主图

`PhotonsExport/GainMapHEIC.swift` 中通用写入器接收 RGBA16 仍生成 8 位主图。请求 10 位时改用 `writeHEIF10Representation`，保留原 8 位写入路径。上游没有切片模块，在 `PhotonsExportTests/ExportMetadataTests.swift` 检查普通照片写入并合并 XMP 后的位深、Apple 辅助图、亮度范围及相机信息。

- 本次只加回归测试时，10 位成品回读为 8 位。修复后 `swift test -j 5 --disable-index-store --disable-automatic-resolution --filter 'ExportMetadataTests|HDRFormatTests|HDRColorSpaceTests'` 通过 28/28。
- 加入 `HDRGainMapTests`，基线带新增测试为 44/46，修复后为 45/46，无跳过。两轮的 `testAppleGainMapCarriesHeadroomAndTMap` 均为 39.6234 dB，低于 40 dB，使用既有 8 位路径。未降低阈值，未测较旧 macOS 或实际显示器观感。已有文件须重新导出。

## PR7-02　按原片尺寸一次计算百分比

`PhotonsUI/ExportSheet.swift`、`photonsctl/export.swift` 已按裁切后原片渲染，向 `PhotonsExport/BatchExport.swift` 明确声明已应用百分比。返回原尺寸像素的其他调用继续由批处理缩放。保留长边、“不扩大”和半尺寸增益图的偶数裁边。上游 `PhotonsUITests/ExportSheetSizingTests.swift` 通过真实批处理回调写出 PNG、ISO HEIC 并使用 ImageIO 解码，像素输入由测试模拟，不依赖 PR7-01。

- 本次只加测试时 11 个断言失败。修复后 402×242 按 50% 输出 201×121，半尺寸增益图输出 200×120，允许和禁止放大的 150% 分别为 603×363 和 402×242。
- `swift test --disable-automatic-resolution --filter 'ExportSheetSizingTests|BatchExportTests|ExportMetadataTests|ExportPresetTests|ExportFileSizeEstimateTests|ExportSheetDraftPersistenceTests'` 通过 84/84，无跳过。
- `swift build --disable-automatic-resolution --product photonsctl` 成功，Debug 的 `photonsctl export batch` 用 `Tests/Fixtures/small-rggb.dng` 实测 100% 和 50% 两个预设，`sips` 回读 1020×1020 和 510×510。未遍历所有 RAW 解码和裁切取整组合。

## PR7-03　推送和提交核对

先将包含两项原始修复及构建配置的个人分支从 `f3e2fef5` 推至 `8fcf5e1a`。随后向个人仓库推送两个独立分支，使用 `gh pr create` 分别提交到上游。2026-12-25 EST 通过 `git ls-remote --heads origin`、`gh pr view` 核对两个 PR 的源分支、提交、目标、文件范围和状态。两份均为 OPEN、非草稿、MERGEABLE，各一笔提交，分别改动 2 和 4 个文件。均未合并。两份变更在各自分支的 `git diff --cached --check` 通过。未跑完整测试套件或等待维护者评审。回退本记录不会关闭 PR 或修改远程分支。
