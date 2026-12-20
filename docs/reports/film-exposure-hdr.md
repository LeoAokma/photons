# 胶片曝光基准和 HDR 高光

基线为 `e4191516`。两项均在 PhotonsCore 共用渲染路径实现，无外部移植、PR 或 issue。各节测试均为本轮执行，按依赖逆序回退。

| 编号 | 验收内容 | 依赖 | 提交定位 |
| --- | --- | --- | --- |
| FS-01 | 增大胶片曝光基准时保留亮部层次，中灰不随等档补偿明显变暗 | 基线 | `git log -1 --oneline --grep='^FS-01 '` |
| FS-02 | 恢复原图高光和“明暗”曝光带来的 HDR 余量 | FS-01 的线性补偿路径 | 待验证 |

## FS-01　按亮度补偿胶片曝光

Mac 和 iPad 滑杆都只编辑 `film.exposure`。原来的 FL-07（`0bfb1e50`）先按基准曝光查表，再统一乘反向增益。片种表输出范围为 0 到 1，基准 +3 EV 会把峰值继续压到 0.125。同乘一个较大的系数仍然无法拉开已经挤在一起的亮部。

`Kernels/film.metal` 仍按整档或小数档曝光显色。用简化肩部曲线 R(Y) = Y / (1 + Y) 估算反向补偿。令 F 为胶片基准 EV、Y 为加基准前的线性 sRGB 亮度（限制在 0 到 1），则 R(Y) / R(2^F × Y) 化简为 (2^−F + Y) / (1 + Y)。此式在黑位也有定义。三个通道共用同一个系数，F 为零时系数为 1。该曲线只用于补偿，片种颜色和影调仍由原表生成。颗粒和空间频率在显示码值域处理后再还原增益。启用空间频率时，中间纹理的第四通道携带增益，空白保持为零，最终由原输入恢复覆盖率。

`RenderGraph.swift` 取消矩阵的固定反向增益并绑定原输入。`FilmSettings.swift` 与中英文本更新提示。`AlgorithmVersion.swift` 将胶片版本从 3 升至 4，仅带胶片的缓存需要重算。`FilmRenderTests` 和 `ThumbFingerprintScope405Tests` 检查渲染和指纹。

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
