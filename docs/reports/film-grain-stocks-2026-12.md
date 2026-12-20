# 双端胶片模拟与本地更新

FG-01 独立清理旧颗粒。FG-ENC 负责仓库密文和构建恢复，FG-02 Portra 800 与 FG-06 Gold 200 依赖它。FG-03 检查 Pro Image 100，FG-04、FG-05 分别核对 Kodacolor 100 和 200。FG-R 独立核查反转片。FG-LOCAL 在功能验收后进行本机替换。记录按提交标题可逐项检索。

## FG-01 在 Mac 和 iPad 仅保留胶片模拟颗粒

移除 DevelopControls、InspectorView、MobileInspector、复制清单中的数量、大小、粗糙度和种子。效果保留去雾。旧文档四个值保留以便往返，退出实际渲染、缩略图参数、快照和 XMP 导出。旧预设不会叠加第二层颗粒。已离线的旧缓存要等原片可用才能重绘。

基于 ef88a9fb，保留 2792f607 后引入的胶片流程。本仓库原创，无外部移植、PR 或 issue。单独回退会重新启用旧值。

本轮用 small-rggb.dng 和中文运行 swift test --disable-automatic-resolution --filter 的 Effects、CopySheet、Panel、Film、Preset、XMP、缓存和兼容性等定向测试，界面 56、导出 22、核心 85、图库 13 共 176 项通过，含无缓存渲染及跨版本预设检查。xcodebuild test 在 iPad Pro 11 英寸 M5 模拟器通过 3 项，包括旧颗粒不渲染、胶片预设和图库往返。未测真机与全量套件。

首轮发现旧颗粒仍参与缩略图键，已更正并验证。另有 ThumbFingerprintScope405Tests 的中性、裁切、去雾 3 条硬编码摘要断言失败。在变更前的 Release 测试产物上用 xcrun xctest 复查，三条均得到与本轮相同的实际值和失败结果。保留原断言，未计入以上通过数。
