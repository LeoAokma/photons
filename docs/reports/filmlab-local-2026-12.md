# FilmLab 本地试用记录

目标为 macOS 的 Photons Studio 本地版。以 a11f1552 为基线，保留单独提交，不推送、不上传 Apple。用户提供的 FilmLab-Python 1.0.0 为无 Git 元数据的目录，未提供 PR 或 issue。后文中的测试均为本轮执行，除非另有说明。

| 编号 | 独立验收内容 | 依赖 |
| --- | --- | --- |
| FL-01 | 12 款片种和独立的胶片曝光，含非破坏性设置、预览及导出渲染 | 基线 |
| FL-02 | 可切换、随胶片曝光变化的空间频率响应 | FL-01 |
| FL-03 | 可切换、随片种和胶片曝光变化的颗粒 | FL-01，渲染顺序接 FL-02 |
| FL-04 | Mac 右栏黑电平与明暗之间的胶片模拟卡片 | FL-01 至 FL-03 |
| FL-05 | 全局原片与编辑结果对比 | 复用原有分屏，验证 FL-01 至 FL-04 |
| FL-06 | 本机发行构建、核对、备份、替换和启动记录 | FL-01 至 FL-05 |

可用 `git log --oneline --grep='^FL-'` 查找本记录对应的提交。回退按后文记录的依赖逆序执行。

## FL-01　胶片颜色与曝光

从用户目录的 `filmlab/spectral.py`（SHA-256 为 `eacbde164b3daee126933e03933b3b97a878cde2c4045e7260be152ce61d243d`）及 CSV 生成 12 个 97³ 网格。可用 `python3.11 scripts/generate-film-tables.py /path/to/FilmLab-Python --check` 核对。保留 D55 和灯光卷的区别、双锚点负片扫描及反转片模型。SwiftPM 打包 13.37 MiB 压缩数据，FilmTables 只保留当前片种，应用不调用 Python。依赖初始基线。

- `PhotonsCore` 的 FilmSettings、EditModel、History、Preset、EditSnapshot 及中英文本支持保存、撤销、预设与选择性复制。旧文档默认无，未选片种不生成渲染阶段。选择无时重置片种参数。
- Stage、RenderGraph、film.metal、ThumbnailCache 接通预览、缩略图与导出。先保留锐化高光余量，在暗角校正后、明暗分区调整前转换到线性 sRGB，按 FilmLab 对数坐标取样，在显示值域插值后还原线性 Rec.2020。胶片曝光取 −3 到 +3 EV，以零偏移同片种的逐像素亮度为目标，只改变颜色响应。明暗曝光仍由原有模块处理。
- 本轮重算对照 12/12 通过，独立 Swift Metal 纹理回读与 Python 量化网格逐字节一致。首轮编译发现 DecodeInputs 的长表达式超时，拆分后重新验证。
- 片种本身按 Python 的 SDR 显色，后续照常经过 Photons 色彩管理。沿用 Photons 解码，不保证 M10-P 显影或 HDR 高光和 Python 成片等同。源项目的技术图采样为近似，来源见原项目 SOURCES.md。其余实现依赖本项，需后退先撤。
- 本次 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'FilmRenderTests|FilmSettingsTests|StageChainShapeTests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline)|CopySheetCardTests|CopySettingsSectionsTests|FieldCoverageTests|HistoryTests/test.*[Ss]tage|CopySheetLightroomTests|PresetSnapshotTests|PresetTests|CopyPasteSettingsTests'` 构建成功，102 项通过。包含全片种参考色、独立曝光、默认锐化高光、无片种旁路与历史记录。未跑全套、iPad 实机或真实胶片配对。

FL-01 提交为 `b1ea044a`。

## FL-02　空间频率模拟

依赖 FL-01。使用用户目录 `filmlab/mtf.py`（SHA-256 为 `65b394ec599d69c4464a787e8544f4c9cae24433ff6d6597c1efa0dd43b46df9`）与十款片种的曲线。厂商资料读图只提供标称响应，曝光关联是本项目的近似。

- `scripts/generate-film-mtf.py` 以原模型为 36 mm 长边拟合多档 RGB 卷积核，保存对称部分。FilmMTF 为当前渲染长边插值，局部放大沿用全幅尺度。RenderGraph、film.metal 实现 9×9 或 19×19 卷积和四分之一分辨率高斯补偿。使用浮点中间值。图像边缘镜像，画布空白不参与补偿。
- 胶片曝光每增加一档，空间响应计算使用的有效长边乘以 2 的 −0.15 次方，模拟更细的成像。低曝光方向更粗。曲线外推在 32768 像素封顶。小尺寸拟合有相互抵消的大权重，故有效长边不超过 384 像素时跳过，384 至 512 平滑过渡。任意长边插值、低频重采样和视口边缘与 OpenCV 可能有小差异。
- FilmSettings、EditModel、历史、复制和中英文文本支持独立开关，默认关。Pro Image 100 与 UltraMax 400 无数据，切换过去会关闭该选项。回退前先撤销后续对开关和渲染路径的引用。
- 本轮生成器验证 4,640 组对称重建及直流增益。运行 `swift test --disable-automatic-resolution --filter 'FilmRenderTests|FilmMTFTests|FilmSettingsTests|FieldCoverageTests'` 20 项通过。含 5207 条纹与 Python 原版对照、放大视口、边缘、灰阶与曝光。未跑全套、实拍大图导出或 iPad。

FL-02 提交为 `4f98c2c9`。提交后以 `scripts/generate-film-mtf.py /Users/leohe/Downloads/FilmLab-Python --check` 完整复算，10 款均通过。

## FL-03　胶片颗粒

依赖 FL-01 和 FL-02。原 Python 未实现颗粒，以下为新设计，无外部移植、PR 或 issue。

- FilmSettings、EditModel、History 与中英文文本添加独立开关。12 款均可用，默认关。与“效果”中的手动颗粒相互独立，同时启用会叠加。
- RenderGraph 与 film.metal 在胶片显色和可选的频率响应之后加入两种尺度、方向不同的确定性噪声。各通道以共享噪声为主，暗部和高光逐渐减弱。颗粒间距随画幅像素、ISO 的 0.28 次方以及胶片曝光变化。负方向更粗，正方向更细。预览的亚像素颗粒衰减。同分辨率下以全幅坐标固定纹理。
- 颗粒仅为视觉模拟，未做实拍颗粒标定。未测试 iPad 或所有分辨率。回退前先撤销引用颗粒控件的后续改动。
- 本轮 `swift test --disable-automatic-resolution --filter 'FilmRenderTests|FilmMTFTests|FilmSettingsTests|FieldCoverageTests'` 24 项通过，含固定坐标、重复出图、曝光和 ISO 对比、开关独立性。Debug `photonsctl render Tests/Fixtures/small-rggb.dng --edit local/filmlab-1218/portra.json --out local/filmlab-1218/portra.jpg --scale 1 --trace-stages` 以 Portra 400、胶片曝光 −0.5、两开关开启输出 1020×1020，包含胶片阶段，像素摘要前缀 34d17273。

FL-03 提交为 `2792f607`。

## FL-04　右侧调整栏

依赖 FL-01 至 FL-03，macOS 原生新增，无移植来源、PR 或 issue。

- InspectorView、InspectorWorkspaceTabs、FilmInspector 及本地化将胶片模拟放在黑电平与明暗之间。默认“无”，可选 12 种片。选“无”或卡片复位清除本组，切换片种保留兼容设置。曝光步长 0.01，每次释放滑杆记录一次，回到 0 也单独提交。两个开关默认关。
- 本轮在简体中文下运行 `swift test --disable-automatic-resolution --filter 'FilmInspectorTests|BlackLevelCardTests/testTheCardSits|InspectorWorkspaceTests|CurvePanelTests/test.*(Order|Workspace|Group|Card)|CopySheetCardTests'`，25 项通过。检查 276 pt 卡片在无、5207、UltraMax 400 下的显示。未跑全套、iPad 或实际照片窗口的手工操作。可独立回退入口，保留底层参数。

FL-04 提交为 `ecb16a51`。

## FL-05a　白平衡拖动预览

FL-05 验证中发现的独立先决修复，基于 FL-04，无外部移植、PR 或 issue。初测使用 small-rggb.dng 时，已有三项白平衡测试与新增的分屏拖动测试失败。首次展示将独立预览的解码器从 auto 回写为 9，后续查不到同一张图。

- CatalogSession 保留能力读回，仅向已载入的图库文档写回版本。LoupeController 白平衡预览根据当前帧的版本和细节设置复用解码结果。回退会影响 FL-05 的拖动预览。
- 本轮以仓库的 small-rggb.dng 运行 `swift test --disable-automatic-resolution --filter 'WhiteBalancePreviewTests|DecoderPolicy555Tests|DecoderModelCardTests'`，40 项通过。含新解码设置尚未出图时的拖动测试，未跑全部机型或全套测试。

FL-05a 提交为 `89747429`。

## FL-05　全局 A/B

复用本仓库的前后分屏，依赖 FL-05a，覆盖 FL-01 至 FL-04。无外部移植、PR 或 issue。

- WorkspaceRootView、EditorWindowController、LoupeCompareSession 及本地化提供可见的 A/B，快捷键 Y 切换，⇧Y 旋转分隔线。默认左侧或上侧为原片，另一侧为所有当前调整。分隔线可拖动。临时显示整幅解码图时，按 A/B 直接回到分屏。不生成编辑历史。
- EditModel 让原片采用新照片默认设置，保留构图和文档元数据。LoupeController 和 ComparisonOriginal 在自定义白平衡、手动解码版本或解码端细节调整下，异步取得原始显影，独立缓存同一照片和分辨率的原片，避免分隔线每次移动重新解码。白平衡拖动预览沿用分屏，缩放过渡避免用已编辑底图填充原片区域。
- 本次用 small-rggb.dng 执行 `swift test --disable-automatic-resolution --filter 'BeforeAfterTests|BeforeAfterUITests|LoupeCompareSessionTests|CompareOriginalKeepsGeometry546Tests|FilmComparisonTests|TopBarChrome423Tests|TopBarStatusClusterTests|WhiteBalancePreviewTests'`，界面 49 项、核心 9 项通过。包含 Metal 两侧逐点比对、独立白平衡与降噪原片、异步全分辨率窗口显示、按键和按钮同步、历史及解码次数。
- 双份显影会增加首次显示等待和内存开销。原片采用 Photons 默认显影和默认锐化，裁切、旋转、透视与编辑侧对齐。未跑 151 MP 实照、iPad 或全套。可独立回退本项，保留下层胶片和白平衡修复。
