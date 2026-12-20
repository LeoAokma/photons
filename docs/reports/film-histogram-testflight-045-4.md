# 胶片双直方图及双端 TestFlight 0.4.5（4）

接续[曝光与显影管线](film-exposure-hdr.md)，基线为 FS-LOCAL2 `d5dba178`。FS-11 和 FS-12 分别依赖 FS-10 `5643c0ea`，FS-13 依赖两端界面，FS-14 和 FS-15 使用同一 FS-13 源码。以下均为本仓库改动，无外部移植、PR 或 issue。测试结果按本次实际运行记录。

## FS-11 在 Mac 成片图下固定胶片输入图

原先滑到显影控件会把胶片卡片内的输入图卷出视野。`PhotonsUI/HistogramCard.swift` 将已有 EV 图排在成片图及其读数下，共用固定栏和同一份预览统计。`FilmInspector.swift` 移除旧位置。无胶片时保留原 90 pt 成片图，开胶片但缺少数据时保留片种参考。渲染和缓存未改。提交 `3cbf71ac`。

`FilmInspectorTests` 使用 276 pt 宽度检查关闭、反转片、负片和无数据时的高度。`InspectorPinnedHeaderTests` 比较 700 pt 高的开启与关闭布局，检查成片图位置与可滚动区域。用 hdr-bracket-a.dng 和 PHOTONS_FILM_SNAPSHOTS 生成中英文截图。中文首次运行 45 项通过，增加固定栏测试后再用英文运行。命令为 `swift test --disable-automatic-resolution --filter 'FilmInspectorTests|FilmSettingsTests|FilmRenderTests/testFilmMeter|HistogramCardHeightTests|InspectorPinnedHeaderTests|InspectorWorkspaceTests|GridHistogramCacheTests'`。未跑全部套件或实机逐图检查。回退本项会把输入图移回胶片卡片。

增加用例后 zh-Hans 46 项全部通过。英文两项新布局检查通过，旧 InspectorPinnedHeaderTests 和 InspectorWorkspaceTests 共 14 处断言失败，其中 13 处硬编码中文，另 1 处未开胶片的 420 pt 合成面板得到 468 pt。实际工作区最小窗口高 780 pt，700 pt 面板在两种语言均通过。未改动旧断言。

## FS-12 在 iPad 检查器同时固定成片与胶片输入（`997276f1`）

依赖 FS-10，复用 FS-05 的 EV 图。原有胶片图随表单滚动，窄窗口的成片图也在表单末尾。`MobileWorkspaceView`、`MobileInspector` 将两图按上下顺序放在滚动区外，使用同一预览帧。横屏用侧栏，竖屏在底栏左侧叠放，窄分屏在控件上方，矮窗能并排时优先给表单一列。`MobileHistogram` 和 `FilmExposurePlot` 在空间不足时缩小绘图区，保留双轴、过曝和触控读数。无胶片时不占用第二张图的位置。选择清空及全景方案不沿用上一张照片的胶片。回退本项可恢复旧表单，不影响 Mac 默认尺寸。

本次使用 iPad Pro 11 英寸 M5 模拟器，运行下列命令并指定 IPadEngineTests 与 IPadUITests 中相应方法。
```sh
xcodebuild -project Apps/iPad/PhotonsIPad.xcodeproj -scheme 'Photons iPad Preview' -configuration Debug -derivedDataPath .build/ipad -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' -disableAutomaticPackageResolution -parallel-testing-enabled NO test
```
首次构建因旧 Debug 测试插件残留散装表被打包检查拦截。对该插件执行仓库的 ipad-test-film-data.sh，宿主 package-film-data.sh verify 通过。未跳过签名或放宽检查。Mac 英文 FilmInspectorTests 及新增固定栏测试 5 项通过。FS-11 提到的 420 pt 高度断言单测重现，实际 700 pt 面板检查通过。

引擎用例 testAdditionalKodakStocksUseThePackagedTables、testFilmSimulationRendersAndRoundTripsThroughTheIPadLibrary、testHDRPreviewPreservesHighlightsAndDeclaresHeadroom、testFilmHistogramsStayOutsideScrollingControlsAcrossWindowSizes 全部通过。实测显影曝光 +1 时输入与成片统计均变化，仅改片种时保留输入统计。界面用例 testFilmInspectorEnablesStockControlsAndResetsInOneUndoStep 实际拖动曝光并检查双图位置、撤销和旋转，testHistogramShowsClippingAndTouchReadout 检查触控读数，两项通过。检查了 Portra 400 实图截图。

初次 testDoubleTapExposureTrackAndTitleResetOnlyExposureAndUndoRestoresIt 的色温拖动读回 3460 K，超出 3000 ±350 K。testPortraitAdjustmentsDockBelowLivePhotoAndFollowRotation 把拍摄信息下方的滑杆当作首屏可见。后者改为先从表单边缘滚至滑杆。加入 500×400 矮窗并排判断后重跑布局、testHistogramAxisAndDisplayClippingMatchMacSemantics 和 testHistogramAdditiveBandsAndPixelCoverageKeepNeutralPeaks 均通过。Mac 简中按 FS-11 命令扩大至整个 FilmRenderTests，64 项全部通过。分屏以布局测试覆盖宽度 320、500、599、600、744、949、950、1024 pt，未模拟每种 iPad 真机和辅助字号。

原色温断言复跑通过。切到变换页后表单保留了先前滚动偏移，竖屏用例补充向上滚至顺时针旋转按钮后再次验证通过。共 6 项不同的引擎用例和 4 项不同的界面用例通过，分轮运行。未跑全部套件。

## FS-13 双端使用 0.4.5（4）与匹配的测试标记（`d79fa0cf`）

依赖 FS-11 `3cbf71ac` 和 FS-12 `997276f1`。内置浏览器核对 Mac 最近构建为（2），iPad 为（3）。Mac Info.plist 已为（4），iPad 工程的 Debug 与 Release 由（3）同步到（4）。更新 PhotonsSubscriptions、scripts/testflight.py 和相应单测，沿用上轮测试开放导出的约定。仅为明确写入 `0.4.5-4` 且版本、构建号和 Studio 包标识匹配的两端测试包放行，保留本机 Mac 原有标识规则。漏标、错号及其他包继续要求订阅。上轮 Python 测试对（3）的断言和实现不符，一并按既有行为校准。`docs/testflight.md` 记录命令标记。该归档仅供 TestFlight，不选作上架包。恢复常规分发需换用新构建号并去掉标记，撤回代码不会改变已经上传的包。

本次 `python3 -B -m unittest discover -s scripts/tests -p test_testflight.py` 12 项通过。`PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'PhotonsSubscriptionTests|FilmInspectorTests|InspectorPinnedHeaderTests|LibraryPreviewUpgradeTests'` 23 项通过。模拟器使用 Studio.xcconfig、PHOTONS_OPEN_TESTFLIGHT=0.4.5-4 及 PHOTONS_TEST_OPEN_EXPORTS，回读包标识、版本和标记匹配。未测线上购买。

本次 `xcodebuild test` 的 testOpenBetaExportsWithoutStoreOrSubscriptionControls 通过，模拟器无订阅入口、无交易并成功生成测试图。构建及上传核验分别记录在 FS-14、FS-15。

## FS-14 Mac TestFlight（`bea07de6`）

FS-13 `d79fa0cf1824492070f68c6b114433887f540158` 为两端唯一构建源码。归档开始前工作区干净，归档期间 `git push origin HEAD:refs/heads/codex/storekit-basic-omni` 从 `e4191516` 前进到该提交，`git ls-remote` 回读相同。仅推源码与文档。签名包、回执与打包脚本留在本机的 `.build/testflight-045-4/` 及 `local/testflight-045-4/`，不纳入 Git。

Mac 前版为 0.4.5（2）。对主包、Vendor/hdrmerge-swift 及 Vendor/ansel-denoise-swift 执行 `swift build --package-path <包> -c release --disable-automatic-resolution`，均成功。沿用 0.4.5（2）的本机归档流程，archive-mac.py 通过 scripts/testflight.py 完成沙盒检查、签名和 PKG。归档 Photons-Studio-Mac-0.4.5-4.xcarchive 通过 verify.py macos、主程序和四个助手的 dSYM UUID、发行签名、描述文件、全景工作进程、11 份 LCC 摘要及测试资源排除检查。回读修订号 d79fa0c。两端版本、标记及 11 个 LCC 摘要相同。两包分别执行 `scripts/package-film-data.sh verify`，各自还原核验 14 份色表和 11 份 MTF，封装文件不同，权限均为 0644。

2026-12-19 美东 23:17:47，`xcodebuild -exportArchive -archivePath …/Photons-Studio-Mac-0.4.5-4.xcarchive -exportPath …/macos-export -exportOptionsPlist local/testflight-035-26/macos-upload.plist` 返回 Upload succeeded 与 EXPORT SUCCEEDED。内置浏览器的 App Store Connect 显示 Mac 0.4.5（4）Processing。旧（2）已在 Testing，无需撤审。

处理完成后，在内置浏览器保存[Mac 0.4.5（4）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/9113dba8-5d55-476c-9612-53b03e92ccd8)的双语 What to Test，加入已有 Developer Beta 和 Private Beta，勾选审核通过自动通知，提交 Beta App Review。回读说明与本机 what-to-test.txt 文本一致，两个组的 Builds 页按 macOS 链接分别显示 Testing 和 Waiting for Review。旧（2）仍在测试。未增加测试者，未发布 App Store，未验证 Mac 通过外审、实际安装或真屏 HDR。还原报告不影响 Apple 端状态，已用构建号不可复用。此次未覆盖本机 Local 安装。

## FS-15 iPad TestFlight 和替换旧审核

依赖 FS-13 `d79fa0cf`，与 FS-14 一同构建。提交为新增本节的 `FS-15`，可用 `git log -1 --format='%h %s' --grep='^FS-15 '` 定位。上轮 iPad 0.4.5（3）等待外测审核，Apple 限制同版本只可同时送审一个构建。

本轮在 PhotonsIPad.xcodeproj 用 Photons iPad Preview 方案、Release、Studio.xcconfig、generic/platform=iOS、手动发行签名、PHOTONS_INCLUDE_BOSTON_SAMPLES=NO 和 FS-13 的匹配标记执行 `xcodebuild archive`。归档 Photons-Studio-iPad-0.4.5-4.xcarchive 成功，verify.py ios、发行签名及描述文件、iPad 设备族 [2]、最低 iPadOS 18.0、dSYM UUID、加密声明、11 份 LCC 摘要和 25 份胶片表校验通过。排除原图、测试插件及 StoreKit 配置。美东时间 2026-12-19 23:16:32，使用 local/testflight-035-26/ios-upload.plist 的 `xcodebuild -exportArchive` 返回 Upload succeeded 和 EXPORT SUCCEEDED。

[新版 iPad（4）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/ios/c04d04fd-d0b1-4286-a90d-53d6f981225c)处理完成后，用内置浏览器保存与 Mac 相同的中英文 What to Test，先加入 Developer Beta。在[旧 iPad（3）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/ios/9c222c7d-27d5-4465-8de8-7d49afc7d145)选择 Remove from Review，回读为 Ready to Submit。新版 Private Beta 随后可选，勾选通过后自动通知，提交 Beta App Review。回读两端的说明和关联组，并在两组 Builds 页面按平台和构建链接确认以下状态。

| 平台及版本 | Developer Beta（6 人） | Private Beta（1 人） |
| --- | --- | --- |
| macOS 0.4.5（4） | Testing | Waiting for Review |
| iPad 0.4.5（4） | Testing | Waiting for Review |
| iPad 0.4.5（3） | Testing | Ready to Submit，已撤审 |
| macOS 0.4.5（2） | Testing | Testing |

没有使旧构建过期，没有添加新测试者或提交正式上架。外测仍需 Apple 批准，未验收真机安装及屏幕 HDR，未等候审核决定。回退报告不能更改 Apple 端状态，上传后不可复用同一构建号。
