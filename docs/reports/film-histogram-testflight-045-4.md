# 胶片双直方图及双端 TestFlight 0.4.5（4）

接续[曝光与显影管线](film-exposure-hdr.md)，基线为 FS-LOCAL2 `d5dba178`。FS-11 和 FS-12 分别依赖 FS-10 `5643c0ea`，FS-13 依赖两端界面，FS-14 和 FS-15 使用同一 FS-13 源码。以下均为本仓库改动，无外部移植、PR 或 issue。测试结果按本次实际运行记录。

## FS-11 在 Mac 成片图下固定胶片输入图

原先滑到显影控件会把胶片卡片内的输入图卷出视野。`PhotonsUI/HistogramCard.swift` 将已有 EV 图排在成片图及其读数下，共用固定栏和同一份预览统计。`FilmInspector.swift` 移除旧位置。无胶片时保留原 90 pt 成片图，开胶片但缺少数据时保留片种参考。渲染和缓存未改。提交以本节的 FS-11 标题定位。

`FilmInspectorTests` 使用 276 pt 宽度检查关闭、反转片、负片和无数据时的高度。`InspectorPinnedHeaderTests` 比较 700 pt 高的开启与关闭布局，检查成片图位置与可滚动区域。用 hdr-bracket-a.dng 和 PHOTONS_FILM_SNAPSHOTS 生成中英文截图。中文首次运行 45 项通过，增加固定栏测试后再用英文运行。命令为 `swift test --disable-automatic-resolution --filter 'FilmInspectorTests|FilmSettingsTests|FilmRenderTests/testFilmMeter|HistogramCardHeightTests|InspectorPinnedHeaderTests|InspectorWorkspaceTests|GridHistogramCacheTests'`。未跑全部套件或实机逐图检查。回退本项会把输入图移回胶片卡片。

增加用例后 zh-Hans 46 项全部通过。英文两项新布局检查通过，旧 InspectorPinnedHeaderTests 和 InspectorWorkspaceTests 共 14 处断言失败，其中 13 处硬编码中文，另 1 处未开胶片的 420 pt 合成面板得到 468 pt。实际工作区最小窗口高 780 pt，700 pt 面板在两种语言均通过。未改动旧断言。
