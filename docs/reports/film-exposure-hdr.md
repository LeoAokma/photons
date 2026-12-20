# 胶片曝光基准和 HDR 高光

基线为 `e4191516`。前两项在 PhotonsCore 共用渲染路径实现，无外部移植、PR 或 issue。各节测试均为本轮执行，按依赖逆序回退。

| 编号 | 验收内容 | 依赖 | 提交定位 |
| --- | --- | --- | --- |
| FS-01 | 增大胶片曝光基准时保留亮部层次，中灰不随等档补偿明显变暗 | 基线 | `441c42bf` |
| FS-02 | 恢复原图高光和“明暗”曝光带来的 HDR 余量 | FS-01 的线性补偿路径 | `51249aba` |
| FS-03 | 从片种响应核对 Provia、给出各片种参考范围 | 基线色表 | `97b99eed` |
| FS-04 | 采集胶片前的相对 EV 分布 | FS-02 | `1fe68d4b` |
| FS-05 | Mac 胶片面板显示直方图和相对基准的窗口 | FS-03、FS-04 | `325afcd8` |
| FS-06 | iPad 胶片面板复用同一窗口 | FS-05 | `6439bea7` |
| FS-07 | 避免默认锐化在大幅提亮后合并不同曝光 | FS-02、FS-04 | `487d93b3` |
| FS-08 | Mac Local 构建号改为 0.4.5（4），沿用本地测试设置 | FS-01 至 FS-07 | `e7779970` |
| FS-LOCAL | 替换并启动本机 Mac 测试包 | FS-08 | `2610ed14` |
| FS-09 | 在显影后采集胶片输入，再做胶片模拟及成片统计 | FS-02、FS-04、FS-07 | `55cacb12` |
| FS-10 | 将显影面板排到胶片模拟前并同步复制设置 | FS-09 | `5643c0ea` |
| FS-LOCAL2 | 更新 Mac 0.4.5（4）Local | FS-08、FS-10 | 本节所在提交 `FS-LOCAL2` |

**现行流程见 FS-09。** 用户后续确定先显影再做胶片模拟。FS-02、FS-04、FS-07 关于剥离显影曝光、等比提亮成片和输入图不随显影曝光变化的描述仅适用于当时的版本。

## FS-01　按亮度补偿胶片曝光

Mac 和 iPad 滑杆都只编辑 `film.exposure`。原来的 FL-07（`0bfb1e50`）先按基准曝光查表，再统一乘反向增益。片种表输出范围为 0 到 1，基准 +3 EV 会把峰值继续压到 0.125。同乘一个较大的系数仍然无法拉开已经挤在一起的亮部。

`Kernels/film.metal` 仍按整档或小数档曝光显色。用简化肩部曲线 R(Y) = Y / (1 + Y) 估算反向补偿。令 F 为胶片基准 EV、Y 为加基准前的线性 sRGB 亮度（限制在 0 到 1），则 R(Y) / R(2^F × Y) 化简为 (2^−F + Y) / (1 + Y)。此式在黑位也有定义。三个通道共用同一个系数，F 为零时系数为 1。该曲线只用于补偿，片种颜色和影调仍由原表生成。颗粒和空间频率在显示码值域处理后再还原增益。启用空间频率时，中间纹理的第四通道携带增益，空白保持为零，最终由原输入恢复覆盖率。

`RenderGraph.swift` 取消矩阵的固定反向增益并绑定原输入。`FilmSettings.swift` 与中英文本更新提示。`AlgorithmVersion.swift` 将胶片版本从 3 升至 4，Mac 的分阶段缩略图指纹只在启用胶片时改变，iPad 预览键使用全局图版本。`FilmRenderTests` 和 `ThumbFingerprintScope405Tests` 检查渲染和指纹。

在本地解包 14 款片种的 97³ 色表，按 Metal 的坐标、三线性插值和 sRGB 逆传递计算灰阶。以下为 Portra 400 的近似线性亮度，尚未应用屏幕限制。

| 输入灰阶 | 原基准 0 | 原基准 +3 | FS-01 基准 +3 |
| --- | --- | --- | --- |
| 0.02 | 0.008 | 0.022 | 0.025 |
| 0.18 | 0.198 | 0.098 | 0.202 |
| 0.72 | 0.601 | 0.119 | 0.470 |
| 1.00 | 0.693 | 0.121 | 0.544 |

改前运行 `swift test --disable-automatic-resolution --filter FilmRenderTests`，13 项通过，原断言要求等档补偿。改后运行以下命令，界面 4、核心 31、图库 11 共 46 项通过，零跳过。Metal 实测确认 +3 EV 的 0.02 至 0.72 跨度超过 4 档，原为 2.45 档。另检查了七档参考色、空间频率、颗粒、缓存、历史和关闭胶片后的旁路。`git diff --check` 通过。

```sh
PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'FilmRenderTests|FilmSettingsTests|FilmMTFTests|FilmComparisonTests|FilmInspectorTests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline|FilmExposure)|CacheVersionTests'
```

补偿是通用近似，未用实拍胶片标定。部分色表在极暗处已有细微起伏，抽样检查最深的反向步进约为线性 0.00002。既有非零基准按新规则重新显色，无需修改编辑文档。本项未解决原图超白与手动曝光的封顶，见 FS-02。未跑全量或 iPad。回退 FS-01 前应先撤销 FS-02。

## FS-02　原图超白和手动曝光都能进入 HDR

依赖 FS-01。先前 S1 已施加“明暗”曝光，后续进入有界色表及颗粒、空间频率处理时亮部被压平。主直方图在显示之前就收不到大于 1 的值。

- `RenderGraph.swift` 在胶片前后矩阵分别除去和还原 S1 的全局曝光增益。`film.metal` 取线性 sRGB 峰值与 1 的较大者，三通道等比除以该系数后再叠加胶片基准显色。颗粒和空间频率之后，连同 FS-01 的补偿一次还原。原图高光无需手动加曝光即可保留级差。“明暗”曝光对普通中性处理做整幅平移。前序高光恢复、局部调整或非线性曲线仍按原顺序参与，组合后不承诺严格逐像素倍乘。
- `AlgorithmVersion.swift` 将胶片版本升至 5。`FilmRenderTests` 覆盖 14 款片种 × 3 种基准、输入 1/2/4/8、彩色高光、MTF、颗粒、默认锐化、曝光平移、直方图、显示余量及 SDR 校样。`ThumbFingerprintScope405Tests` 对照第 4 版。`HDRGainMapTests` 对 Portra 400 基准 +1、手动 +2 的 SDR 灰阶用例真正写出 HEIC 并回读 ISO 增益图。`IPadEngineTests` 检查 Provia 明暗 +3 的双模式预览。
- 亮度扩展是 Photons 的 HDR 映射。Mac 编辑预览仍受最高亮度设置（默认 +2.3 EV）、显示屏余量和校样模式约束。缩略图、iPad 和 Mac HDR 导出沿用各自的默认 +2.3 EV，未同步 Mac 编辑预览的自定义设置。胶片前已裁掉的细节无法找回。未测硬件屏幕、实拍配对或全量套件。撤销本项先撤回依赖它的 EV 测量和面板。

本轮同 FS-01 的环境变量，首次用 `swift test --disable-automatic-resolution --filter` 在 FS-01 选择集上追加 `|HighlightCeilingTests|HistogramTests|HDRGainMapTests|HDRColorSpaceTests`。新增 SDR 白点精确相等断言读到半精度 0.9995，改用 0.001 容差且保留不得超过 1 的断言。非胶片的 `testAppleGainMapCarriesHeadroomAndTMap` 未过，39.198 dB 低于 40 dB。用本轮修改前已存在的 Release 产物运行 `xcrun xctest -XCTest PhotonsExportTests.HDRGainMapTests/testAppleGainMapCarriesHeadroomAndTMap .build/release/PhotonsExportTests.xctest` 得到同一结果，未改该阈值。复测命令如下，Mac 84 项通过，1 项因缺固定路径 L1030433.dng 跳过。iPad Pro 11 英寸 M5 模拟器 3 项通过。`git diff --check` 通过。

```sh
PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'FilmRenderTests|FilmSettingsTests|FilmMTFTests|FilmComparisonTests|FilmInspectorTests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline|FilmExposure)|CacheVersionTests|HighlightCeilingTests/test(The|AnExposureZero)|HistogramTests|HDRGainMapTests/test(LightExposure|ISOR|JPEGISO|LinearExit)|HDRColorSpaceTests'
xcodebuild -project Apps/iPad/PhotonsIPad.xcodeproj -scheme 'Photons iPad Preview' -configuration Debug -derivedDataPath .build/ipad -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' -only-testing:PhotonsIPadTests/IPadEngineTests/testFilmSimulationRendersAndRoundTripsThroughTheIPadLibrary -only-testing:PhotonsIPadTests/IPadEngineTests/testHDRPreviewPreservesHighlightsAndDeclaresHeadroom -only-testing:PhotonsIPadTests/IPadEngineTests/testAdditionalKodakStocksUseThePackagedTables test CODE_SIGNING_ALLOWED=NO
```

## FS-03　以曝光基准为零点的片种参考窗口

原来的显色 LUT 是受扫描、透射转换和 SDR 输出约束的结果。有效曝光窗口应看显色前的特性曲线。`FilmStock.swift` 添加片种范围、依据和负片开放亮端，供 FS-05 与 FS-06 读取。这里的范围只用于标记，不参与像素剪切、编辑文档或缓存指纹。

[富士 Provia 100F AF3-036E 第 6 页第 18 节](https://asset.fujifilm.com/www/us/files/2020-03/dc6e1c21c643f82b7fb393cef94d524a/Provia100FAF3-036E.pdf#page=6) 给出日光、1/50 秒、E-6 或 CR-56、Status A 的三色特性曲线。横轴是 log₁₀ H，纵轴是光学密度 D = −log₁₀ T，T 为透射率。[柯达感光测定手册第 2 页](https://www.kodak.com/content/products-brochures/Film/Basic-Photographic-Sensitometry-Workbook.pdf#page=2) 给出密度定义。曝光相差一档对应横轴相差 log₁₀ 2，纵向变化取决于局部斜率。

下表基于项目制表来源 FilmLab-Python 1.0 的 RDPIII/hd.csv。该目录无 Git 元数据。`tools/digitize.py` 中 reversal 按相对最低密度高 0.745 的平均密度确定中灰，约对应 18% 相对透光。0 EV 是本项目胶片曝光基准，非厂家在图上给出的零点。RGB 一栏按本地 RDPIII.film 中性轴的三线性插值列出 8 位等效码值，不含 FS-02 的 HDR 扩展或任何补偿。

| 相对曝光 | R 密度 | G 密度 | B 密度 | 色表 RGB |
| ---: | ---: | ---: | ---: | --- |
| −4 | 2.94 | 3.08 | 2.94 | 4、4、5 |
| −3.5 | 2.71 | 2.82 | 2.71 | 7、7、8 |
| −3 | 2.41 | 2.52 | 2.41 | 14、14、16 |
| 0 | 0.84 | 0.84 | 0.84 | 118、118、118 |
| +2 | 0.22 | 0.22 | 0.22 | 223、223、223 |
| +2.5 | 0.16 | 0.16 | 0.16 | 238、238、238 |
| +3 | 0.12 | 0.12 | 0.12 | 248、248、248 |
| +3.5 | 0.09 | 0.09 | 0.09 | 255、255、255 |

Provia 采用用户实测 −3 至 +2.5 EV。亮端已经接近最低密度，暗端透过的光很少，范围外仍有响应。资料没有规定所有画面在这两点变成纯黑和纯白。其他两款反转片按 Provia 两端相对片基的平均净密度作对应估算。负片采取独立估算，暗端取三色各自净密度均达到 0.10 的位置，亮端记录三通道仍上升的末个采样位置。0.10 是这里选择的估算阈值，并非厂家保证的可用界限。部分曲线在数据边界仍明显上升，例如 [Portra 400 技术图第 4 页](https://www.kodakprofessional.com/sites/default/files/2025-07/e4050.pdf#page=4) 对应的项目密度样本在 +6 至 +6.5 仍增加约 0.08 到 0.10。负片高端标为开放，不据此推测实际饱和点。Pro Image 的灰点和尾端读图尤其有限。

本轮 `python3.11 scripts/measure-film-latitude.py ~/Downloads/FilmLab-Python/filmlab/data local/film-extend-1219/portra local/film-extend-1219/gold` 在 14 组原始密度表上复核读数。后两组为 FG-02 和 FG-06 的制表输入。这些本地制表目录不在 Git 中，仅复算需要。数值均为近似，保留一位小数供绘制。

| 片种 | 暗端 EV | 亮端参考 EV |
| --- | ---: | ---: |
| Provia 100F | −3 | +2.5 |
| E100 | −2.8 | +2.5 |
| Velvia 50 | −2.7 | +2.4 |
| Portra 160、800 | −3.5 | +6.5 开放 |
| Portra 400、Ektar 100、Gold 200 | −3.7 | +6.5 开放 |
| 5203 | −4.5 | +6.5 开放 |
| 5207、5219 | −4.7 | +6.5 开放 |
| 5213 | −4.2 | +6.5 开放 |
| Pro Image 100 | −5 | +5.7 开放 |
| UltraMax 400 | −4 | +6.5 开放 |

本轮 `swift test --disable-automatic-resolution --filter 'FilmSettingsTests|FilmRenderTests/testReversalStocksMatchFilmLabTransmissionWithAndWithoutMTF'` 在 Mac 通过 14 项，零跳过。`git diff --cached --check` 通过。未重拍色卡、实测其他胶卷或运行全套。回退前先撤销 FS-06、FS-05。

## FS-04　单独测量胶片收到的光

依赖 FS-02。成片直方图包含显色、扫描、明暗和显示处理，无法倒推底片曝光分布。`RenderGraph.swift` 和 `histogram_sample.metal` 在胶片查表和 HDR 分离之前，以最长边 256 像素的等距网格读取当前画面，覆盖区域以外及透明像素不计。仅在启用胶片且请求直方图时运行，原始解码、无胶片、导出常规出图和探针不增加读回。命中成片缓存时逐级走已有缓存，确保能取得胶片前的画面。

`FilmExposureHistogram.swift` 按胶片一致的原色矩阵和亮度权重计算。令 Y 为去掉“明暗”全局增益后、尚未做 HDR 分离的非负线性 sRGB 亮度，F 是胶片面板中的曝光基准，横轴为 log₂(Y / 0.18) + F。图上 0 EV 对应的原始亮度为 0.18 × 2^−F。增加一档基准后，同一像素向右移动一档，窗口相对零点不变。每档 16 格，可见范围 −8 到 +8，内部两侧各留 3 档，超出坐标的计数落在两端。纯黑归第一格。范围只影响读图，不裁切照片或主直方图。

`Histogram.swift`、`HistogramSnapshot.swift` 随现有测量保存可选计数。iPad 的 MobileEngine 及 Mac 的 ThumbnailProvider、GridHistogramController、PreviewHistogramService 透传并按需补测。新渲染只读一轮原片，旧成片预览已有 JPEG 但没有胶片输入计数时，选中后需要从可读原片重新取样。离线预览仍可使用，不能从已有成片推算的计数留空。旧缓存可解码。只保存分箱，不另存图像。

本次 Mac 以 FS-01 环境运行 `swift test --disable-automatic-resolution --filter 'FilmRenderTests|HistogramSnapshotTests|HistogramLetterboxTests|HistogramSampleTests|HistogramTests|HistogramCacheTests|GridHistogramCacheTests|HistogramMatte372Tests|HistogramHeadroomRefreshTests|ThumbnailHDRCacheTests/testFilmMeter|FilmSettingsTests'`，界面 21、核心 70、图库 2 共 93 项通过，零跳过。含 FilmRenderTests 的六档灰阶、缓存命中和无缓存、黑色与透明像素、SDR/HDR、介入曲线前的黑电平，以及 ThumbnailHDRCacheTests 的 small-rggb.dng 实际预览与旧缓存补测。FS-02 的 iPad 模拟器命令再次运行，IPadEngineTests 3 项通过，含重开库后读数一致。`git diff --cached --check` 通过。未测全量或真机。等距取样可能遗漏极小的亮点，密集纹理可能有采样误差。回退本项前先撤销 FS-07、FS-06、FS-05。

## FS-05　Mac 胶片输入直方图

依赖 FS-03、FS-04。`FilmInspector.swift` 在选中片种时将当前直方图的 filmInput 和胶片基准传入 `PhotonsWorkspaceUI/FilmExposurePlot.swift`。由 `Package.swift` 声明共用面板对 PhotonsCore 的依赖。灰色表示当前照片在胶片变换前的像素分布。白虚线固定在 0 EV，金色窗口按片种变化，负片亮端开放。拖动基准直接重排计数，不必等待新渲染。没有输入数据时显示中英文提示，不填示例数据。中英文帮助分别解释读图、扫描和显示条件。主直方图仍表示成片。

本轮在 276 点宽的 Mac 面板中以 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/hdr-bracket-a.dng"`、`PHOTONS_FILM_SNAPSHOTS="$PWD/.build/fs05zh"`、`PHOTONS_LANGUAGE=zh-Hans` 运行 `swift test --disable-automatic-resolution --filter 'FilmInspectorTests|FilmSettingsTests|FilmRenderTests/testFilmMeter|InspectorWorkspaceTests|GridHistogramCacheTests'`。32 项通过。英文环境下 InspectorWorkspaceTests 有 11 个断言写死中文标题，改以英文重跑其余 20 项全部通过，零跳过。已检查中英文实图、无读数、关闭状态及片种长名的截图。早期布局预览的三角分布仅来自测试，已改用 RAW 预览。测试未指定 RAW 时使用三个灰阶。`git diff --cached --check` 通过。未测全量、真屏 HDR 和 iPad。回退前先撤销 FS-06。

## FS-06　iPad 胶片面板

依赖 FS-05。`MobileInspector.swift` 取当前预览帧的 filmInput 和编辑中的基准，将同一张图置于胶片基准下方。`FilmExposurePlot.swift` 允许点击标题查看说明，在 iPad 采用说明文字大小和较大的触控范围。`IPadUITests.swift` 检查关闭时隐藏、Portra 400 的估算范围和实际计数已到达、修改曝光、空间频率和颗粒、重置后隐藏及撤销后恢复。保留检查器截图供核对成片与胶片输入两处读数。

本轮使用 FS-02 的 xcodebuild 命令，去除 CODE_SIGNING_ALLOWED=NO，增加 `-disableAutomaticPackageResolution -parallel-testing-enabled NO -only-testing:PhotonsIPadUITests/IPadUITests/testFilmInspectorEnablesStockControlsAndResetsInOneUndoStep`。iPad Pro 11 英寸 M5 模拟器两轮各通过 3 项引擎测试和 1 项 UI 测试。第二轮确认滚动后画面同时包含灰色输入分布和金色参考窗口。Mac 复跑 FS-05 的中文选择集 32 项通过，零跳过。`git diff --cached --check` 通过。模拟器 EDR 为 1，验证的是数值与界面，未测真机屏幕或所有旋转及字号组合。可单独回退本项。

## FS-07　默认锐化保留高曝光的分布

依赖 FS-02、FS-04。默认锐化发生在“明暗”增益之后、胶片模拟之前。原先启用胶片时在此把线性值封顶为 64。“明暗”加 8 档时，原值 0.72 和 1.44 都先变为 64，取回输入曝光后都只剩 0.25，两处峰合到约 +0.47 EV。

`RenderGraph.swift` 将有胶片的锐化输出限制设为中间纹理的最大有限值 65504，最终亮度上限仍在显色后应用。无胶片路径不变。`s3_10_sharpen.metal` 同步参数注释。`Stage.swift` 更新该分支的锐化缓存键，`AlgorithmVersion.swift` 将胶片版本 5 升为 6，通用锐化仍为 4。`ThumbFingerprintScope405Tests` 检查第 5 版胶片缩略图需要更新，未开启胶片的指纹保持原样。`SharpenScaleTests` 之前仍将胶片登记为第 1 版，本轮随此次升级同步为 6。

修改前运行 `swift test --disable-automatic-resolution --filter 'FilmRenderTests/testFilmMeterKeepsSeparatePeaks|SharpenScaleTests/testTheSharpenGeneration'`，新灰阶用例复现 8 处峰位计数为零，版本登记与旧值 5 也不符。修复后以下 Mac 命令验证 147 项，界面 37、导出 8、核心 89、图库 13 全部通过。新用例以默认锐化和“明暗”0、+4、+8 观察 +2、+3 EV 两块灰阶，也检查基准 −3 时 +9、+10 的亮部在 +6、+7 分开。iPad 按 FS-06 再跑引擎与 UI 共 4 项通过。本轮定向测试无跳过。`git diff --cached --check` 通过。

```sh
PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'FilmRenderTests|HistogramSnapshotTests|HistogramLetterboxTests|HistogramSampleTests|HistogramTests|HistogramCacheTests|GridHistogramCacheTests|HistogramMatte372Tests|HistogramHeadroomRefreshTests|ThumbnailHDRCacheTests/testFilmMeter|FilmSettingsTests|FilmInspectorTests|FilmComparisonTests|FilmMTFTests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline|FilmExposure)|HDRGainMapTests/test(LightExposure|ISOR|JPEGISO|LinearExit)|HDRColorSpaceTests|HighlightCeilingTests/testThe|CacheVersionTests|SharpenScaleTests|InspectorWorkspaceTests'
```

本次选择集不含 FS-02 记录的非胶片增益图精度失败和缺外部照片的跳过项，未跑全量或实机 HDR。超出中间格式精度、原始读入时已经丢失的信息仍无法复原。可单独回退本项，回退后上述极端曝光会再次合并。

## FS-08　Mac 0.4.5（4）Local 版本

依赖 FS-01 至 FS-07。用户在构建过程中将本机测试版本指定为 0.4.5（4）。原构建 3 的任务完成了编译，工作树检测在打包前中止了该任务，未用该产物替换。`scripts/App-Info.plist` 仅更新 Mac 构建号。旧 Local 包有明确的开放测试导出标记，沿用该设置时，`PhotonsSubscriptions.swift` 对 0.4.5（4）限定 macOS、本地包标识 com.nousresearch.photons 和显式匹配的测试标记。普通构建仍按原流程检查订阅。iPad 版本、对外分发脚本和商店包策略不变。

本次 `plutil -lint scripts/App-Info.plist` 通过，读回构建号为 4。以 FS-01 的环境运行 `swift test --disable-automatic-resolution --filter 'PhotonsSubscriptionTests|FilmInspectorTests|LibraryPreviewUpgradeTests|SourceVolumeMonitorTests'`，19 项通过，零跳过。检查本地包、对外包、无标记和错号。单独调用 testflight.py 的 open_testflight_build 确认对外分发仍拒绝 0.4.5-4 标记。`git diff --cached --check` 通过。本项未安装或分发，未跑全量。回退源码不会替换已安装应用。无外部移植、PR 或 issue。

## FS-LOCAL　安装并启动 0.4.5（4）Local

依赖 FS-08（`e7779970`，包含 FS-01 至 FS-07）。按用户要求替换本地 Mac 版本。重新运行 `swift build -c release --disable-automatic-resolution` 成功。在独立的 PHOTONS_APP 路径用 `scripts/bundle-app.sh release` 打包，核对包标识和版本后沿用本机测试配置，写入对应 0.4.5-4 标记并重新 ad hoc 签名。安装包代码标记 `e777997`，本提交仅记录部署。

- 正常退出正在运行的 0.4.5（3）Local，将旧包（577f350）完整移动到仓库的 `local/film-hdr-487d93b3/previous/Photons Studio 0.4.5 (3) Local.app`。该目录由 Git 忽略。
- 安装并打开 `~/Applications/Photons Studio 0.4.5 (4) Local.app`，NSWorkspace 报告完成启动并核对实际进程路径。包内版本 0.4.5，构建号 4。arm64 UUID 为 A3BBBCBF-FD53-3613-9995-8A57E44639AF，与本轮 Release 一致。未改动其他安装包。
- 本次两包均通过 `codesign --verify --deep --strict`。新包 4 个助手签名、模型、图标、11 个 LCC 均已核对。3 份 Metal 文件和双语资源与源码一致。安装前后 `scripts/package-film-data.sh verify` 均验证 14 份显色表、11 份空间频率表。Release 的 `photonsctl render` 对 hdr-bracket-a.dng 实际导出 17 张 JPEG，14 款片种、关闭状态、Provia 调基准和调明暗的像素摘要均不同。`plutil -lint` 和 `git diff --cached --check` 通过。
- 本轮未重跑全量测试或测量实际显示屏亮度。定向回归分别见 FS-07、FS-08。未上传、发布或安装 iPad。若需回退，先退出（4），将备份的（3）移回 ~/Applications 后打开。回退报告提交本身不改变已装版本。无外部移植、PR 或 issue。

## FS-09　先显影再模拟胶片

依赖 FS-02、FS-04、FS-07。此前在胶片前除以曝光增益、在胶片后还原，三段影调和对比度也排在胶片之后。现在曝光、黑白色阶、阴影、中间调、高光和对比度都先作用于画面。胶片面板从此时的纹理采样，胶片基准 F 对应的坐标为 log₂(Y / 0.18) + F，Y 包含已施加的显影曝光。切换片种、空间频率或颗粒不改变输入。顶部直方图沿用成片采样，含胶片及后续色彩等调整。显影与胶片基准是两个独立编辑字段。成片受胶片非线性响应影响，加一档曝光不保证成片的每个像素都翻倍。

`Stage.swift` 和 `RenderGraph.swift` 将胶片移至色调和对比度之后、色彩之前，保留存储标识。启用胶片的 S2 和锐化先保留半精度范围，`s1_8_contrast.metal` 防止极端增益溢出，`film.metal` 两条输出路径在还原 HDR 亮度后应用最高亮度。无胶片路径不变。`FilmExposureHistogram.swift` 去掉对显影曝光的抵消，更新 `FilmSettings.swift` 和中英文说明。分阶段缓存与实际顺序一致，S2 区分是否保留胶片输入，成片限幅属于胶片键。胶片算法版本从 6 升到 7。已有编辑无需迁移，有显影调整的胶片照片将按新顺序显色。

本轮按 FS-07 的 Mac 命令，选择集追加 `|StageChainShapeTests|DehazeLinearTests/testNeutralHasNoDehazeStage|HDRCurveTests/testMountPointAndKeyChain|GlobalContrastTests`，共 163 项通过（界面 37、导出 8、核心 105、图库 13）。FilmRenderTests 用预先加曝光的参考输入对照显影曝光，验证其余 6 个滑杆、切换片种、缓存、极端对比度、+8 EV、MTF、颗粒、HDR 和校样。FilmSettingsTests、ThumbFingerprintScope405Tests 等检查链及指纹。FS-02 的 iPad 模拟器命令运行 3 项引擎测试通过，含调曝光与切换片种时的双图对照。零跳过，`git diff --cached --check` 通过。未测全量和实机 HDR。回退先撤销 FS-10 的提示和界面位置，已装应用需另行替换。

## FS-10　显影面板放到胶片之前

依赖 FS-09。Mac 和 iPad 中文将“明暗”改名为“显影”，调整顺序为白平衡、黑电平、显影、胶片模拟、色彩。自动调整、帮助及复制清单同步。英文沿用 Light，原有“开发”面板仍为 Develop，保留编辑字段、预设和历史存储标识。涉及 InspectorView、InspectorWorkspaceTabs、MobileInspector、EditSnapshot、中文资源、UISmokeRunner 及相应测试。

本轮使用 FS-01 的 Mac 环境，`swift test --disable-automatic-resolution --filter 'FilmInspectorTests|InspectorWorkspaceTests|BlackLevelCardTests|LightCardTests|CurvePanelTests/testTheCurveCardSits|CopySettingsSectionsTests|CopySheetCardTests|CopySheetCoverageTests|CopyPasteSettingsTests|PhotonsSubscriptionTests'` 共 85 项通过，1 项 BlackLevelCardTests 的自动黑电平测试因缺少 L1030415.dng 跳过。另运行 `swift build -c release --disable-automatic-resolution` 通过。iPad 模拟器按 FS-06 命令追加 testDoubleTapExposureTrackAndTitleResetOnlyExposureAndUndoRestoresIt。3 项引擎通过，初次 2 项 UI 在温度滑杆和颗粒开关只露出一部分时拖动或点击到工具栏区域。调整 IPadUITests 的滚动判断，等待控件可用并完全滚入工具栏上方。重跑该项及 testFilmInspectorEnablesStockControlsAndResetsInOneUndoStep，2 项均通过，断言保持原样。`git diff --cached --check` 通过。

未跑全量或真机。可单独回退界面顺序和名称，渲染顺序仍由 FS-09 决定。本项无移植、PR 或 issue。

## FS-LOCAL2　更新本机同版本测试包

依赖 FS-08、FS-09 及 FS-10（`5643c0ea`）。使用 FS-10 的 Release 编译产物，执行 `scripts/bundle-app.sh release`。保留 0.4.5（4）Local 及测试导出设置，Info.plist 仅修订号变化。用本地 ad hoc 签名。正常退出上次运行的版本 e777997，把整个包归档到 `local/film-develop-55cacb12/previous/Photons Studio 0.4.5 (4) Local.app`。将新包移到原路径 `~/Applications/Photons Studio 0.4.5 (4) Local.app` 并启动。NSWorkspace 确认完成启动，进程路径和修订号 5643c0e 均匹配。回退时先退出新版，保存当前包后再将归档移回原路径。

本轮 `photonsctl render` 用 hdr-bracket-a.dng 对照上一次 17 张 JPEG，未改显影参数的 16 张全部逐字节一致，Provia 显影曝光 +2 的一张按新顺序改变。新旧包 `codesign --verify --strict --deep` 通过。新包 arm64 UUID 0C3FFFF8-8265-381F-A43F-C8E45A503511 与 Release 一致。核对 4 个助手、11 个 LCC、降噪模型、图标、4 份相关 Metal 文件和中英文资源。安装前后 `scripts/package-film-data.sh verify` 均通过，含 14 份显色表与 11 份空间频率表。回读安装包中的“显影”、自动按钮及胶片帮助正确。`git diff --cached --check` 通过。本项仅记录安装，未测实机 HDR 观感、未发布或更新 iPad 安装包，回退报告不会改变已装版本。
