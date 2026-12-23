# SLICE-07　Mac 本地切片版 0.4.5（6）

用户要求在本机打开新版。依赖[双端构建 SLICE-04](slice-ipad-testflight.md) 的 `ac8ea068`，包含[Mac 切片 SLICE-01 及 SLICE-02](slice-export-options.md)。本机版沿用上一个 Local（5）的应用标识和开放导出方式。SLICE-05、06 的两个 TestFlight 归档已经从 `ac8ea068` 单独生成，未包含本机版变更。

## SLICE-07　本机标记（本节首次提交）

原有本机规则只识别到（5）。在 `Sources/PhotonsWorkspaceUI/PhotonsSubscriptions.swift` 为 macOS 的 `com.nousresearch.photons` 增加版本 0.4.5、构建号 6、显式标记 `PhotonsOpenTestFlight=0.4.5-6` 的匹配。未标记的普通包仍启用订阅。同步 `Tests/PhotonsUITests/PhotonsSubscriptionTests.swift` 和 `docs/testflight.md`。回退此提交后重新打包将不再对该 Local 构建开放导出。无外部移植。

本次 `PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter PhotonsSubscriptionTests` 11/11 通过，`swift build --disable-automatic-resolution -c release --product Photons` 成功，有编译警告。未验证线上订阅或重跑全套测试。安装与启动单独记录。

## SLICE-07-local　安装与启动（本节所在提交）

基于干净的 SLICE-07 `0320655b`。在 `local/slice-045-6/` 留存本机打包及检查脚本、签名和启动日志。沿用 `local/ph-disk-045-5/` 的本机流程，修改版本、源修订及本地化检查键。运行 `bash local/slice-045-6/package-local.sh` 调用 `scripts/bundle-app.sh release`，加入本机标记后以 ad hoc 重签，适用于本机。核对与（5）的 Info.plist，仅构建号、源修订、测试标记变化。

- `codesign --verify --deep --strict` 在打包及安装后均通过。4 个辅助程序签名、HDR 合并与降噪程序 SHA-256、14 份色表、11 份 MTF 表、简中与英文本地化均通过。主程序 UUID 与 Release 一致，为 `2877CDB8-743D-357D-954E-C55935EADF45`。安装后可执行文件 SHA-256 为 `a6545be1c73c5d2491159b3aa08a6125893a51f50b10878ed0bb3f7927231532`。
- 未发现运行中的旧版。将新包移入 `~/Applications/Photons Studio 0.4.5 (6) Local.app` 后执行 `open`。`swift local/slice-045-6/check-running.swift` 确认只有一个主进程，路径匹配、启动完成，窗口 1442 × 913。未操作用户图库或在本机版中覆盖导出。
- 原 `~/Applications/Photons Studio 0.4.5 (5) Local.app` 原位保留。需要回退时正常退出（6）再打开（5）。本记录不改应用或 TestFlight，撤回记录不会撤销安装。
