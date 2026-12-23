# SLICE-07　Mac 本地切片版 0.4.5（6）

用户要求在本机打开新版。依赖[双端构建 SLICE-04](slice-ipad-testflight.md) 的 `ac8ea068`，包含[Mac 切片 SLICE-01 及 SLICE-02](slice-export-options.md)。本机版沿用上一个 Local（5）的应用标识和开放导出方式。SLICE-05、06 的两个 TestFlight 归档已经从 `ac8ea068` 单独生成，未包含本机版变更。

## SLICE-07　本机标记（本节首次提交）

原有本机规则只识别到（5）。在 `Sources/PhotonsWorkspaceUI/PhotonsSubscriptions.swift` 为 macOS 的 `com.nousresearch.photons` 增加版本 0.4.5、构建号 6、显式标记 `PhotonsOpenTestFlight=0.4.5-6` 的匹配。未标记的普通包仍启用订阅。同步 `Tests/PhotonsUITests/PhotonsSubscriptionTests.swift` 和 `docs/testflight.md`。回退此提交后重新打包将不再对该 Local 构建开放导出。无外部移植。

本次 `PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter PhotonsSubscriptionTests` 11/11 通过，`swift build --disable-automatic-resolution -c release --product Photons` 成功，有编译警告。未验证线上订阅或重跑全套测试。安装与启动单独记录。
