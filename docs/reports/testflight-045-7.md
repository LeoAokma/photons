# Photons Studio 0.4.5（7）双端 TestFlight

本轮从 `e8d1d425` 开始，包含[移轴全景及覆盖裁切](panorama-coast-coverage.md)和[HEIF 导出及百分比修复](heif-photo-slices.md)。根据用户要求上传至 TestFlight 的 Developer Beta（DB）与 Private Beta（PB），不涉及正式上架或其他组。沿用[上轮构建 6](slice-ipad-testflight.md)的 Studio 测试包和分组流程。用 `git log --oneline --grep='^TF7-'` 可查对应提交。

| 编号 | 范围 | 依赖 | 提交 |
| --- | --- | --- | --- |
| TF7-01 | Studio 0.4.5（7）构建配置、测试标记及验证 | 基线 | 本节所在提交 |
| TF7-02 | macOS 归档、上传、分组 | TF7-01 | 待执行 |
| TF7-03 | iPad 归档、上传、分组 | TF7-01 | 待执行 |

## TF7-01　版本和测试包范围

- 内置浏览器在 Photons Studio 的 iOS 和 macOS 列表确认上一版均为 0.4.5（6）。`scripts/App-Info.plist` 和 `Apps/iPad/PhotonsIPad.xcodeproj/project.pbxproj` 将两端的构建号设为 7。延续上一版仅限测试包的开放导出，`PhotonsSubscriptions.swift` 和 `scripts/testflight.py` 仅在显式传入匹配版本的 `0.4.5-7` 且应用标识为 Studio 时适用。普通构建、iPad Preview 和 Mac Local 不增加例外。更新对应单测及 `docs/testflight.md`。本次需求来自用户，无外部移植、PR 或 issue。
- 本轮 `plutil -lint` 验证上述 plist 和 pbxproj 均合法。`python3 -B -m unittest discover -s scripts/tests -p test_testflight.py` 12/12 通过，`PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter PhotonsSubscriptionTests` 12/12 通过，`git diff --cached --check` 通过。
- Studio 方案沿用上轮 iPad Pro 11 英寸 M5 模拟器与 Debug 配置，标记设为 0.4.5-7。分别执行 `xcodebuild test` 的 `IPadEngineTests/testSliceOutputSettingsRespectContainerAndDepth`、`testSliceExportWritesHDRAndSDRGroupsAndProtectsCancelledReplacement` 和 `IPadUITests/testOpenBetaExportsWithoutStoreOrSubscriptionControls`，3/3 通过。签名宿主回读为 Studio、0.4.5（7）、标记 0.4.5-7。未测试真机、线上购买或全量套件。回退源码不会撤销 Apple 侧上传，已用的构建号不可复用。
- 本机另按用户要求，取消尚未执行的旧版 JPEG 切片表单并正常退出，用独立本机包 `local/slice-heif/Photons Studio HEIF Local.app` 打开同一图库，确认单个主进程和可见主窗口。此包为刚完成的 HEIF 修复版 `eb94ebc9`，沿用 Local 0.4.5（6），与上传的 Studio 构建 7 分开保留。
