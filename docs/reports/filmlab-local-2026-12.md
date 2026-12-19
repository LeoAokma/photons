# FilmLab 本地试用记录

目标为 macOS 的 Photons Studio 本地版。以 a11f1552 为基线，保留单独提交，不推送、不上传 Apple。用户提供的 FilmLab-Python 1.0.0 为无 Git 元数据的目录，未提供 PR 或 issue。后文中的测试均为本轮执行，除非另有说明。

| 编号 | 独立验收内容 | 依赖 |
| --- | --- | --- |
| FL-01 | 12 款片种和独立的胶片曝光，含非破坏性设置、预览及导出渲染 | 基线 |
| FL-02 | 可切换、随胶片曝光变化的空间频率响应 | FL-01 |
| FL-03 | 可切换、随片种和胶片曝光变化的颗粒 | FL-01，渲染顺序接 FL-02 |
| FL-04 | Mac 右栏黑电平与明暗之间的胶片模拟卡片 | FL-01 至 FL-03 |
| FL-05a | 白平衡预览跟随驻留图像，修复首次展示后找不到解码结果的问题 | FL-05 验证期间独立修复 |
| FL-05 | 全局原片与编辑结果对比 | FL-05a，复用原有分屏，验证 FL-01 至 FL-04 |
| FL-06 | 本机发行构建、核对、备份、替换和启动记录 | FL-01 至 FL-05 |
| FL-07 | 胶片按输入曝光显色，在线性输出反向补偿，保留非线性影调 | FL-01 至 FL-04，替代 FL-01 最初的逐像素亮度匹配 |
| FL-08 | 重新构建、验证并替换试用版 | FL-07，延用 FL-06 本地配置 |
| FL-09 | 以虚拟画幅长边映射空间频率与颗粒，支持保存和撤销 | FL-01 至 FL-03、FL-07 |
| FL-10 | 在空间频率和颗粒开关上方选择画幅 | FL-04、FL-09 |
| FL-11 | 本机画幅版构建、样片验证和替换 | FL-10，沿用 FL-08 的本地配置 |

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

FL-05 提交为 `dc1f4a04`。

## FL-06　本地构建、安装和交付

本节所在提交仅更新记录，可用 `git log -1 --oneline --grep='^FL-06 '` 定位。基于 FL-05 的干净源码构建，版本角标为 `dc1f4a0`。无新移植、PR 或 issue。本机完成，未推送，未上传 TestFlight 或 App Store。

### 本轮验证

- 本机 SwiftPM Release 构建通过。主包使用 `swift build -c release --disable-automatic-resolution`。在 `Vendor/ansel-denoise-swift` 和 `Vendor/hdrmerge-swift` 各构建一次 Release。
- 用 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --skip-build --filter 'FilmInspectorTests|BlackLevelCardTests/testTheCardSits|InspectorWorkspaceTests|CurvePanelTests/test.*(Order|Workspace|Group|Card)|CopySheetCardTests|BeforeAfterTests|BeforeAfterUITests|LoupeCompareSessionTests|CompareOriginalKeepsGeometry546Tests|FilmComparisonTests|TopBarChrome423Tests|TopBarStatusClusterTests|WhiteBalancePreviewTests|WhiteBalancePreviewTests|DecoderPolicy555Tests|DecoderModelCardTests|FilmMTFTests|FilmRenderTests|FilmSettingsTests|StageChainShapeTests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline)|CopySettingsSectionsTests|FieldCoverageTests|HistoryTests/test.*[Ss]tage|CopySheetLightroomTests|PresetSnapshotTests|PresetTests|CopyPasteSettingsTests'` 复核已构建的同版 Debug 测试，界面 119、导出 19、核心 81、图库 2，共 221 项通过，零失败。日志为 `local/filmlab-1218/regression.log`。未跑仓库全部测试和 iPad。
- Release 的 `photonsctl render` 逐款渲染 small-rggb.dng 测试图。12 份 JPEG 都经过胶片阶段，像素摘要互异，Portra 400 与 Debug 输出逐字节相同。胶片曝光 −0.5 EV，颗粒打开，有空间频率数据的片种同时启用该选项。
- 使用同一 Portra 400 配置和 `--scale 1 --trace-stages` 导出本机的 IQ4 转换 DNG `P0007775.dng`，输出 14204×10652。单次耗时 4.73 秒，其中 GPU 约 819 毫秒。这张暗场照片用于验证大图尺寸和导出。另用全景 DNG `B0001168_pano.dng` 在 1/8 尺寸检查无胶片和 Portra 400 的城市夜景。照片和日志只保留在忽略目录 `local/filmlab-1218/`。
- 通过 `PHOTONS_APP=… scripts/bundle-app.sh release` 暂存，按现有本地试用版配置写入匹配的 0.4.4-2 标记并本机签名。用本地 check-local.py 校验应用版本、主程序 UUID、4 个辅助程序和 11 份校正文件，`codesign --verify --deep --strict` 通过。12 个色表、10 个空间频率数据文件、Metal 源和中英文本与源目录逐个核对通过。

### 已替换的应用

- 原路径为 `/Users/leohe/Applications/Photons Studio 0.4.4 (2) Local.app`。正常请求退出匹配该路径和 com.nousresearch.photons 的应用，确认退出后移动旧包并装入 Release，保留版本 0.4.4 (2)。未操作 /Applications 下的另一个版本。
- 旧包 `9b893e2` 备份为 `local/filmlab-1218/backup/Photons Studio 0.4.4 (2) Local-9b893e2.app.backup`。移动前后主程序 SHA-256 一致，备份签名通过。新程序 UUID 为 `DD8B8BEF-6556-3A5B-BC69-0552081E5BDB`。需要回退时退出本地应用，保留新版，将备份完整移回上述原路径并恢复 .app 文件名。只回退 Git 记录不会改变安装。旧版无法显示新增胶片效果。
- 启动后核对主窗口为 Panorama-Demo，角标 `dc1f4a0`。进入 IQ4 test 文件夹的 `P0001635.IIQ` 单图。右栏黑电平、胶片模拟、明暗顺序正确，预设为无。实机点击 A/B 验证开启，按 Y 验证关闭，保留该单图供试用。没有修改该照片的编辑参数。
- 限制沿用各节。颗粒和胶片曝光对频率的影响是拟合模拟，未做实拍胶片标定。若已独立显影并在分屏期间修改全局解码偏好，原片缓存可能暂时沿用旧偏好，关开 A/B 会刷新。这一边界来自代码检查，本轮未实测。

FL-06 提交为 `b8b5fff5`。

## FL-07　先增加胶片曝光，再补偿相反档数

本次调整覆盖 FL-01 最初的逐像素亮度匹配。基于 FL-06，依赖 FL-01 至 FL-04。正向曝光参考用户提供的 FilmLab-Python 1.0.0 的 `filmlab/render.py` 中 `render_linear`，SHA-256 为 `7efe345c6d6363e17b3ecc46107b1444b8f0242d996277a022aa1c326181d5cd`。该目录无 Git 元数据，无 PR 或 issue。反向补偿按本次要求新增。

- `film.metal` 将胶片前的线性 RGB 乘以 2 的 EV 次方，再按片种显色。移除逐像素 0 EV 亮度恢复及色度压缩。空间频率和颗粒仍按胶片曝光变化。RenderGraph 将等档反向补偿合入胶片最后一步的线性 RGB 转换，有无空间频率均只执行一次。补偿使用 LightGroup 的曝光增益函数。
- 例如明暗曝光 +0.5 EV、胶片曝光 +1 EV，原有明暗调节保留 +0.5 EV，胶片显色前再乘 2，完成显色和可选模拟后统一乘 0.5。补偿没有单独的滑杆、存储或历史记录。影调、对比度和明暗分布可以随胶片曲线自然改变。调整提示已同步中英文。
- `StageAlgorithmVersion.film` 从 1 升至 2。在两种高清缩略图缓存上验证启用胶片会更新指纹，未启用的保持原指纹。既有非零胶片曝光直接按新算法显示。负档反向补偿可产生大于 1 的线性输出，继续使用 Photons 的高光和显示上限。回退本提交并重建即可恢复旧算法。
- 本轮运行 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'FilmRenderTests|FilmSettingsTests|FilmMTFTests|FilmComparisonTests|FilmInspectorTests|BeforeAfterUITests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline|FilmExposure)|CacheVersionTests'`。界面 13 项、核心 24 项、图库 11 项，共 48 项通过。覆盖 Portra 400 七档正负 EV、暗部抬升与高光压缩、手动曝光独立、空间频率两种路径、高光余量、颗粒、原片对比、缓存失效及撤销。
- 参考色经原项目的 Python 采样函数读取已烘焙网格计算，未启动 Windows GUI 或重新拟合光谱。另用 Debug 工具渲染 B0001168_pano.dng 的 1/8 画幅，固定明暗 +0.5 EV，打开空间频率和颗粒，核查胶片 −1、0、+1 EV 的明暗与反差变化。未跑全套或 iPad。

FL-07 提交为 `0bfb1e50`。

## FL-08　反向曝光试用版

依赖 FL-07，沿用 FL-06 的本机配置。此节仅为本轮验证与安装记录，提交可用 `git log -1 --oneline --grep='^FL-08 '` 定位。无新移植、PR 或 issue，未推送或上传 Apple。

- `swift build -c release --disable-automatic-resolution` 在干净的 0bfb1e50 上通过。用 `scripts/bundle-app.sh release` 暂存并按原有 0.4.4 (2) 配置进行本地签名。签名、版本、主程序 UUID、辅助程序、校正文件、Metal 源、色表、频率数据及中英文资源检查通过。本次主程序 UUID 为 `52FD127B-AC54-3551-82CE-A63CBCBB3553`。
- 同一版已编译的测试用例运行 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --skip-build --filter 'FilmInspectorTests|BlackLevelCardTests/testTheCardSits|InspectorWorkspaceTests|CurvePanelTests/test.*(Order|Workspace|Group|Card)|CopySheetCardTests|BeforeAfterTests|BeforeAfterUITests|LoupeCompareSessionTests|CompareOriginalKeepsGeometry546Tests|FilmComparisonTests|TopBarChrome423Tests|TopBarStatusClusterTests|WhiteBalancePreviewTests|WhiteBalancePreviewTests|DecoderPolicy555Tests|DecoderModelCardTests|FilmMTFTests|FilmRenderTests|FilmSettingsTests|StageChainShapeTests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline)|CopySettingsSectionsTests|FieldCoverageTests|HistoryTests/test.*[Ss]tage|CopySheetLightroomTests|PresetSnapshotTests|PresetTests|CopyPasteSettingsTests|CacheVersionTests|ThumbFingerprintScope405Tests/testFilmExposure'`。界面 119、导出 19、核心 83、图库 11，共 232 项通过，包含 FL-07 的针对性测试。未跑全部用例、iPad 或实拍胶片标定。
- Release 的 `photonsctl render` 对 IQ4 转换 DNG `P0007775.dng` 使用明暗 +0.5 EV、Portra 400 胶片 −1 EV，打开空间频率与颗粒，以 `--scale 1 --trace-stages` 成功输出 14204×10652 JPEG。单次耗时 4.99 秒，包含解码和写盘。
- 同一城市全景 `B0001168_pano.dng` 在 1/8 尺寸下固定明暗 +0.5 EV 和同一片种、开关，胶片曝光分别 −1、0、+1 EV。三份样片放在本机 `local/filmlab-1219/samples/`，均能与对应的 Debug 导出逐字节匹配。对输出 JPEG 做 sRGB 逆转换，再计算线性亮度第 90 与第 10 百分位之比的 log₂，分别为 5.08、4.69 和 3.84 档。这是本次样图统计，其他场景和片种的变化可不同。
- **另发现的导出问题**　该全景 DNG 的 0 EV 首次 Release 输出和 Debug 输出不同，右下局部出现暗带。重复导出时两种构建均得到过正常与异常结果。关闭胶片、只保留明暗 +0.5 EV 后，五次独立导出有一次出现同样暗带。参考样片选用无暗带的输出。原因未定，本轮没有改动通用 DNG 解码路径。日志和复现文件在 `local/filmlab-1219/`，未加入版本库。
- 通过正常退出替换 `/Users/leohe/Applications/Photons Studio 0.4.4 (2) Local.app`，确认启动角标为 `0bfb1e5`。恢复至重启前的 291 MP 全景 `B0000613-Pano.dng` 单图，Portra 400、胶片曝光与明暗曝光各 0.00 EV、两个模拟开关均关。未修改照片参数。
- 前版 `dc1f4a0` 的签名与主程序摘要在移动后验证通过，备份为 `local/filmlab-1219/backup/Photons Studio 0.4.4 (2) Local-dc1f4a0.app.backup`。需要恢复时先退出本地应用，保留新版，将该完整备份恢复为原路径和文件名。回退此记录不会改变已安装应用。

## FL-09　虚拟画幅与成片比例

依赖 FL-01、FL-02、FL-03 和 FL-07（`0bfb1e50`）。本次在原有 36 mm 标定基础上加画幅映射，保留胶片曝光与明暗分离。回退需先撤 FL-10。旧版无法解释新的画幅选择。

- FilmSettings、EditModel、JSONValue、History 系列及双语字段加入 APS 23.6、135 36、6×9 84、4×5 127、8×10 254 mm。旧照片和未知值沿用 135。预设、复制、撤销和单项还原支持画幅。只要选了片种，即便两个开关都关也记住画幅。选“无”重置这一组。
- FilmMTF、RenderGraph 和胶片阶段版本 3 以整张成片长边除以画幅长边得到 px/mm，再乘 36 转为原表的等效像素。将同一值乘以 2^(−0.15 × 胶片 EV) 用于 MTF 和颗粒。例图 10000 px 选 4×5，得到 78.7402 px/mm，0 EV 时等效长边 2834.65 px。已拼接的成片走同样的编辑流程。局部窗口沿用整帧比例，拼接工作区的直接合成导出未变。
- 原有颗粒是两层旋转、平滑插值的格点噪声，82% 共享、18% 分通道。ISO 100、0 EV 的基准间距为 0.0072 mm，按 (ISO / 100)^0.28 和上述 EV 因子缩放。低于 1 px 时将间距下限设为 1 px 并成比例减弱强度。胶片显色后的 sRGB 亮度 Y 通过 √(4Y(1−Y)) 调制强度，局部密度不决定间距。未做实测颗粒标定。
- `scripts/generate-film-mtf.py` 与 10 份 FilmData 频率表上限从 32768 扩到 131072 等效像素，可覆盖 60000 px、APS、−3 EV。更高等效长边仍按上限处理 MTF，颗粒独立换算。沿用 ≤384 等效像素跳过 MTF、至 512 渐入的规则。Pro Image 100 与 UltraMax 400 仍缺 MTF。
- 依据用户提供且无 Git 元数据的 FilmLab-Python 1.0.0，`filmlab/mtf.py` SHA-256 为 `65b394ec599d69c4464a787e8544f4c9cae24433ff6d6597c1efa0dd43b46df9`，无 PR 或 issue。执行 `python3.11 -B scripts/generate-film-mtf.py /Users/leohe/Downloads/FilmLab-Python --check`，10 份表每份 230 + 362 条通过，另核对扩展前的系数记录逐字节不变。
- 本次首轮测试的新增断言将画幅误置于缓存版本后，修正测试后执行 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'FilmSettingsTests|FilmRenderTests|FilmMTFTests|FieldCoverageTests|ForwardCompatTests|FilmComparisonTests|FilmInspectorTests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline|FilmExposure)'`，核心 39、界面 3、图库 3 共 45 项通过。Metal 在五幅不同长边、同为 60 px/mm 的条纹图上，固定坐标的渲染块完全相同。另测同图切换画幅、分别启用两种模拟、关闭后颜色不变、窗口一致性、历史与预设。未跑全量或 iPad。

## FL-10　右栏选择画幅

依赖 FL-04 与 FL-09（`c4564c4d`）。PhotonsUI/FilmInspector 将新菜单放在胶片曝光和两个模拟开关之间，显示画幅与长边毫米数。未选片种时禁用。可以先指定画幅，再单独开启任一项，没有 MTF 的片种仍可使用颗粒。中英文提示说明换算依据。无移植、PR 或 issue。撤销本提交隐藏选择入口，保留 FL-09 的渲染支持。

- 执行 `PHOTONS_FILM_SNAPSHOTS="$PWD/local/filmlab-format-1219" PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'FilmInspectorTests|BlackLevelCardTests/testTheCardSits|InspectorWorkspaceTests|CurvePanelTests/test.*(Order|Workspace|Group|Card)|CopySheetCardTests'`，本轮 26 项通过，含 FilmInspectorTests 的选择、撤销、重做、切换片种和重置。检查 276 pt 的中文卡片后将两个下拉菜单右对齐，重新验证通过。无片种、VISION3 250D 和 UltraMax 400 的截图位于本地 `local/filmlab-format-1219/`。未做其他语言逐一目视、iPad 或全量回归。

## FL-11　画幅试用版的安装与原尺寸验证

本次交付包含 FL-09（`c4564c4d`）和 FL-10（`82179045`）。本节记录提交可用 `git log -1 --oneline --grep='^FL-11 '` 定位。沿用 FL-08 的本地配置，无新移植、PR 或 issue。未推送或上传 Apple。

- 在干净的 `82179045` 运行 `swift build -c release --disable-automatic-resolution` 及 `scripts/bundle-app.sh release`，暂存到本机并本地签名。核对主程序 UUID `855DDF01-2D9C-3C10-8931-5FC61E4F1DCD`、签名、4 个辅助程序、11 个校正文件、胶片色表和 MTF、Metal 文件及中英文资源，均通过。
- 本次执行 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --skip-build --filter 'FilmInspectorTests|BlackLevelCardTests/testTheCardSits|InspectorWorkspaceTests|CurvePanelTests/test.*(Order|Workspace|Group|Card)|CopySheetCardTests|BeforeAfterTests|BeforeAfterUITests|LoupeCompareSessionTests|CompareOriginalKeepsGeometry546Tests|FilmComparisonTests|TopBarChrome423Tests|TopBarStatusClusterTests|WhiteBalancePreviewTests|DecoderPolicy555Tests|DecoderModelCardTests|FilmMTFTests|FilmRenderTests|FilmSettingsTests|StageChainShapeTests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline)|CopySettingsSectionsTests|FieldCoverageTests|HistoryTests/test.*[Ss]tage|CopySheetLightroomTests|PresetSnapshotTests|PresetTests|CopyPasteSettingsTests|CacheVersionTests|ThumbFingerprintScope405Tests/testFilmExposure'`。界面 120、导出 19、核心 89、图库 11，共 239 项通过，包含上文相关的定向用例。未跑完整测试集或 iPad，未用胶片扫描样本标定。
- 用 Release 的 `photonsctl render` 分别对 `local/iiq-compat/P0007775.dng` 和 `local/out/boston-593-594/final/B0000593_pano.dng` 运行 `--scale 1 --trace-stages`。固定 Portra 400、胶片曝光 −1 EV、明暗曝光 +0.5 EV，并开启空间频率和颗粒。每张图分别使用 APS、135、6×9、4×5、8×10，均成功输出，两个系列各有五个不同的像素摘要。
- 第一张为 14204×10652 暗场，135 的 JPEG 用 `cmp` 与 FL-08 的 `local/filmlab-1219/iq4-portra-minus1.jpg` 对照，逐字节相同。第二张为 21296×8802 的波士顿拼接图。APS 的等效长边约 36045 px，超过旧表的上限。五次全景导出单次 5.40 至 6.14 秒，均确认包含胶片阶段，已检查缩略预览。五张原尺寸 JPEG 放在本机 `local/filmlab-format-1219/samples/panorama/`。本次未重测 FL-08 中另一张全景缩小导出时的间歇暗带。
- 正常退出后替换 `/Users/leohe/Applications/Photons Studio 0.4.4 (2) Local.app` 并重启。实机显示 `8217904`，在 M10P 单图中确认胶片卡片位于黑电平与明暗之间。片种为“无”时，画幅显示 135 · 36 mm 并禁用，下面依次为空间频率和颗粒。恢复文件夹时界面查询超时一次，重新读取时已在 M10P，当前为 `M10P1946.DNG`，未继续切回重启前的 `M10P1967.DNG`，未调整图库照片参数。
- 前版备份为 `local/filmlab-format-1219/backup/Photons Studio 0.4.4 (2) Local-0bfb1e5.app.backup`，移动后主程序摘要和签名验证通过。需要还原时先正常退出应用，另存新版，将完整备份放回上述安装路径并恢复原名。仅回退此记录不影响已安装软件，旧版按 135 处理画幅。
