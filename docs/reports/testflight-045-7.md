# Photons Studio 0.4.5（7）双端 TestFlight

本轮从 `e8d1d425` 开始，包含[移轴全景及覆盖裁切](panorama-coast-coverage.md)和[HEIF 导出及百分比修复](heif-photo-slices.md)。根据用户要求上传至 TestFlight 的 Developer Beta（DB）与 Private Beta（PB），不涉及正式上架或其他组。沿用[上轮构建 6](slice-ipad-testflight.md)的 Studio 测试包和分组流程。用 `git log --oneline --grep='^TF7-'` 可查对应提交。

| 编号 | 范围 | 依赖 | 提交 |
| --- | --- | --- | --- |
| TF7-01 | Studio 0.4.5（7）构建配置、测试标记及验证 | 基线 | `8fcf5e1a` |
| TF7-02 | macOS 归档、上传、分组 | TF7-01 | 本节所在提交 |
| TF7-03 | iPad 归档、上传、分组 | TF7-01 | 待执行 |

## TF7-01　版本和测试包范围

- 内置浏览器在 Photons Studio 的 iOS 和 macOS 列表确认上一版均为 0.4.5（6）。`scripts/App-Info.plist` 和 `Apps/iPad/PhotonsIPad.xcodeproj/project.pbxproj` 将两端的构建号设为 7。延续上一版仅限测试包的开放导出，`PhotonsSubscriptions.swift` 和 `scripts/testflight.py` 仅在显式传入匹配版本的 `0.4.5-7` 且应用标识为 Studio 时适用。普通构建、iPad Preview 和 Mac Local 不增加例外。更新对应单测及 `docs/testflight.md`。本次需求来自用户，无外部移植、PR 或 issue。
- 本轮 `plutil -lint` 验证上述 plist 和 pbxproj 均合法。`python3 -B -m unittest discover -s scripts/tests -p test_testflight.py` 12/12 通过，`PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter PhotonsSubscriptionTests` 12/12 通过，`git diff --cached --check` 通过。
- Studio 方案沿用上轮 iPad Pro 11 英寸 M5 模拟器与 Debug 配置，标记设为 0.4.5-7。分别执行 `xcodebuild test` 的 `IPadEngineTests/testSliceOutputSettingsRespectContainerAndDepth`、`testSliceExportWritesHDRAndSDRGroupsAndProtectsCancelledReplacement` 和 `IPadUITests/testOpenBetaExportsWithoutStoreOrSubscriptionControls`，3/3 通过。签名宿主回读为 Studio、0.4.5（7）、标记 0.4.5-7。未测试真机、线上购买或全量套件。回退源码不会撤销 Apple 侧上传，已用的构建号不可复用。
- 本机另按用户要求，取消尚未执行的旧版 JPEG 切片表单并正常退出，用独立本机包 `local/slice-heif/Photons Studio HEIF Local.app` 打开同一图库，确认单个主进程和可见主窗口。此包为刚完成的 HEIF 修复版 `eb94ebc9`，沿用 Local 0.4.5（6），与上传的 Studio 构建 7 分开保留。

## TF7-02　macOS 归档、上传与测试组

基于 TF7-01 的干净源码 `8fcf5e1a`。运行 `swift build -c release --disable-automatic-resolution` 构建主程序和 hdrmerge、ansel-denoise。使用 `PHOTONS_OPEN_TESTFLIGHT=0.4.5-7` 及 `scripts/testflight.py` 的发行流程归档。

- 本次 `python3 -B local/testflight-045-7/verify.py macos local/testflight-045-7` 和 `scripts/package-film-data.sh verify` 通过。核验 Studio 标识、0.4.5（7）、测试标记、Apple Distribution 签名、描述文件、主程序和 4 个辅助程序的 dSYM、沙盒内全景工作进程、11 份 LCC 和 14 份色彩表、11 份 MTF 表。无样片、StoreKit 测试文件或测试包。包内源码标识为 `8fcf5e1`，主程序 UUID 为 `C0B5183D-5EAC-3AD2-AAEB-8676168ED6DF`。
- 本地验证的安装包 `.build/testflight-045-7/mac/Photons-Studio.pkg` 的 SHA-256 为 `db92766993bf284db717b466da047abd42abc758568a4849ee08ce74490220e7`。实际上传使用签名归档，`xcodebuild -exportArchive -archivePath .build/testflight-045-7/Photons-Studio-Mac-0.4.5-7.xcarchive -exportPath .build/testflight-045-7/macos-export -exportOptionsPlist local/testflight-035-26/macos-upload.plist` 于 2026-12-25 01:11:51 EST 返回 Upload succeeded 和 EXPORT SUCCEEDED，退出码 0。保留构建号并上传符号。
- 在内置浏览器确认 [macOS 0.4.5（7）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/4a76d0f2-ca80-4c9c-bebd-eda2b56b1468) 由 Processing 转为 Complete、Ready to Submit。在唯一启用的英文栏中保存中英双语 What to Test 并刷新回读，覆盖普通照片与切片的 HDR HEIF 10 位、切换 HDR 和 SDR、50% 缩放、移轴海面拼接及覆盖裁切。先加入 Developer Beta，再为 Private Beta 保留自动通知并提交 TestFlight 外测审核。按构建链接回读 DB 为 Testing，PB 为 Waiting for Review，尚未向外测开放。
- 未安装 TestFlight 发行包，未改动测试成员、旧构建或正式上架状态。回退此报告无法撤销上传、审核或分组。与两份[上游导出修复 PR](upstream-export-prs-045-7.md)的合并状态无关。
