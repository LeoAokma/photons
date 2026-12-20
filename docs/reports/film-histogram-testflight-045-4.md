# 胶片双直方图及双端 TestFlight 0.4.5（4）

接续[曝光与显影管线](film-exposure-hdr.md)，基线为 FS-LOCAL2 `d5dba178`。FS-11 和 FS-12 分别依赖 FS-10 `5643c0ea`，FS-13 依赖两端界面，FS-14 和 FS-15 使用同一 FS-13 源码。以下均为本仓库改动，无外部移植、PR 或 issue。测试结果按本次实际运行记录。

## FS-11 在 Mac 成片图下固定胶片输入图

原先滑到显影控件会把胶片卡片内的输入图卷出视野。`PhotonsUI/HistogramCard.swift` 将已有 EV 图排在成片图及其读数下，共用固定栏和同一份预览统计。`FilmInspector.swift` 移除旧位置。无胶片时保留原 90 pt 成片图，开胶片但缺少数据时保留片种参考。渲染和缓存未改。提交 `3cbf71ac`。

`FilmInspectorTests` 使用 276 pt 宽度检查关闭、反转片、负片和无数据时的高度。`InspectorPinnedHeaderTests` 比较 700 pt 高的开启与关闭布局，检查成片图位置与可滚动区域。用 hdr-bracket-a.dng 和 PHOTONS_FILM_SNAPSHOTS 生成中英文截图。中文首次运行 45 项通过，增加固定栏测试后再用英文运行。命令为 `swift test --disable-automatic-resolution --filter 'FilmInspectorTests|FilmSettingsTests|FilmRenderTests/testFilmMeter|HistogramCardHeightTests|InspectorPinnedHeaderTests|InspectorWorkspaceTests|GridHistogramCacheTests'`。未跑全部套件或实机逐图检查。回退本项会把输入图移回胶片卡片。

增加用例后 zh-Hans 46 项全部通过。英文两项新布局检查通过，旧 InspectorPinnedHeaderTests 和 InspectorWorkspaceTests 共 14 处断言失败，其中 13 处硬编码中文，另 1 处未开胶片的 420 pt 合成面板得到 468 pt。实际工作区最小窗口高 780 pt，700 pt 面板在两种语言均通过。未改动旧断言。

## FS-12 在 iPad 检查器同时固定成片与胶片输入

依赖 FS-10，复用 FS-05 的 EV 图。原有胶片图随表单滚动，窄窗口的成片图也在表单末尾。`MobileWorkspaceView`、`MobileInspector` 将两图按上下顺序放在滚动区外，使用同一预览帧。横屏用侧栏，竖屏在底栏左侧叠放，窄分屏在控件上方，矮窗能并排时优先给表单一列。`MobileHistogram` 和 `FilmExposurePlot` 在空间不足时缩小绘图区，保留双轴、过曝和触控读数。无胶片时不占用第二张图的位置。选择清空及全景方案不沿用上一张照片的胶片。回退本项可恢复旧表单，不影响 Mac 默认尺寸。

本次使用 iPad Pro 11 英寸 M5 模拟器，运行下列命令并指定 IPadEngineTests 与 IPadUITests 中相应方法。
```sh
xcodebuild -project Apps/iPad/PhotonsIPad.xcodeproj -scheme 'Photons iPad Preview' -configuration Debug -derivedDataPath .build/ipad -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' -disableAutomaticPackageResolution -parallel-testing-enabled NO test
```
首次构建因旧 Debug 测试插件残留散装表被打包检查拦截。对该插件执行仓库的 ipad-test-film-data.sh，宿主 package-film-data.sh verify 通过。未跳过签名或放宽检查。Mac 英文 FilmInspectorTests 及新增固定栏测试 5 项通过。FS-11 提到的 420 pt 高度断言单测重现，实际 700 pt 面板检查通过。

引擎用例 testAdditionalKodakStocksUseThePackagedTables、testFilmSimulationRendersAndRoundTripsThroughTheIPadLibrary、testHDRPreviewPreservesHighlightsAndDeclaresHeadroom、testFilmHistogramsStayOutsideScrollingControlsAcrossWindowSizes 全部通过。实测显影曝光 +1 时输入与成片统计均变化，仅改片种时保留输入统计。界面用例 testFilmInspectorEnablesStockControlsAndResetsInOneUndoStep 实际拖动曝光并检查双图位置、撤销和旋转，testHistogramShowsClippingAndTouchReadout 检查触控读数，两项通过。检查了 Portra 400 实图截图。

初次 testDoubleTapExposureTrackAndTitleResetOnlyExposureAndUndoRestoresIt 的色温拖动读回 3460 K，超出 3000 ±350 K。testPortraitAdjustmentsDockBelowLivePhotoAndFollowRotation 把拍摄信息下方的滑杆当作首屏可见。后者改为先从表单边缘滚至滑杆。加入 500×400 矮窗并排判断后重跑布局、testHistogramAxisAndDisplayClippingMatchMacSemantics 和 testHistogramAdditiveBandsAndPixelCoverageKeepNeutralPeaks 均通过。Mac 简中按 FS-11 命令扩大至整个 FilmRenderTests，64 项全部通过。分屏以布局测试覆盖宽度 320、500、599、600、744、949、950、1024 pt，未模拟每种 iPad 真机和辅助字号。

原色温断言复跑通过。切到变换页后表单保留了先前滚动偏移，竖屏用例补充向上滚至顺时针旋转按钮后再次验证通过。共 6 项不同的引擎用例和 4 项不同的界面用例通过，分轮运行。未跑全部套件。
