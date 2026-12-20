# 胶片曝光基准和 HDR 高光

基线为 `e4191516`。前两项在 PhotonsCore 共用渲染路径实现，无外部移植、PR 或 issue。各节测试均为本轮执行，按依赖逆序回退。

| 编号 | 验收内容 | 依赖 | 提交定位 |
| --- | --- | --- | --- |
| FS-01 | 增大胶片曝光基准时保留亮部层次，中灰不随等档补偿明显变暗 | 基线 | `441c42bf` |
| FS-02 | 恢复原图高光和“明暗”曝光带来的 HDR 余量 | FS-01 的线性补偿路径 | 按标题 `FS-02` 查找 |
| FS-03 | 从片种响应核对 Provia、给出各片种参考范围 | 基线色表 |
| FS-04 | 采集胶片前的相对 EV 分布 | FS-02 |
| FS-05 | Mac 胶片面板显示直方图和相对基准的窗口 | FS-03、FS-04 |
| FS-06 | iPad 胶片面板复用同一窗口 | FS-05 |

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
- 亮度扩展是 Photons 的 HDR 映射。图像仍受用户最高亮度设置（默认 +2.3 EV）、显示屏余量和校样模式约束。胶片前已裁掉的细节无法找回。未测硬件屏幕、实拍配对或全量套件。撤销本项先撤回依赖它的 EV 测量和面板。

本轮同 FS-01 的环境变量，首次用 `swift test --disable-automatic-resolution --filter` 在 FS-01 选择集上追加 `|HighlightCeilingTests|HistogramTests|HDRGainMapTests|HDRColorSpaceTests`。新增 SDR 白点精确相等断言读到半精度 0.9995，改用 0.001 容差且保留不得超过 1 的断言。非胶片的 `testAppleGainMapCarriesHeadroomAndTMap` 未过，39.198 dB 低于 40 dB。用本轮修改前已存在的 Release 产物运行 `xcrun xctest -XCTest PhotonsExportTests.HDRGainMapTests/testAppleGainMapCarriesHeadroomAndTMap .build/release/PhotonsExportTests.xctest` 得到同一结果，未改该阈值。复测命令如下，Mac 84 项通过，1 项因缺固定路径 L1030433.dng 跳过。iPad Pro 11 英寸 M5 模拟器 3 项通过。`git diff --check` 通过。

```sh
PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'FilmRenderTests|FilmSettingsTests|FilmMTFTests|FilmComparisonTests|FilmInspectorTests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline|FilmExposure)|CacheVersionTests|HighlightCeilingTests/test(The|AnExposureZero)|HistogramTests|HDRGainMapTests/test(LightExposure|ISOR|JPEGISO|LinearExit)|HDRColorSpaceTests'
xcodebuild -project Apps/iPad/PhotonsIPad.xcodeproj -scheme 'Photons iPad Preview' -configuration Debug -derivedDataPath .build/ipad -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' -only-testing:PhotonsIPadTests/IPadEngineTests/testFilmSimulationRendersAndRoundTripsThroughTheIPadLibrary -only-testing:PhotonsIPadTests/IPadEngineTests/testHDRPreviewPreservesHighlightsAndDeclaresHeadroom -only-testing:PhotonsIPadTests/IPadEngineTests/testAdditionalKodakStocksUseThePackagedTables test CODE_SIGNING_ALLOWED=NO
```
