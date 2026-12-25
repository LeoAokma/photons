# 普通照片和社交媒体切片的 HDR HEIF 导出

基线为 `fb812098`。本次用户反馈切片没有 10 位选项，要求与普通照片导出对齐。以下改动来自本次排查，无外部移植、PR 或 issue。用 `git log --oneline --grep='^HEIF-0'` 可查对应提交。

| 编号 | 行为 | 依赖 | 提交 |
| --- | --- | --- | --- |
| HEIF-01 | Apple 增益图 HEIC 的主图按请求写入 8 或 10 位 | 基线 | `78c6c21d` |
| HEIF-02 | Mac 切片沿用普通照片导出的编码设置 | HEIF-01 | `24422c97` |
| HEIF-03 | 格式菜单标明 HEIF 和 HEIC 的关系 | 独立 | 本节所在提交 |

## HEIF-01　普通照片和切片共用的 Apple 增益图编码器

在 macOS 27.3 用 Display P3 和半尺寸 Apple 增益图复现。旧版将 10 位数据放在 16 位缓冲区中，调用 Core Image 常规 HEIF 写入接口，生成的主图只有 8 位。独立探针使用同一幅渐变图，RGBA16 和 RGBAh 两种输入均读回 8 位。改用专用接口后，主图属性和解码的每通道位数均为 10，Apple 辅助图仍存在，读回亮度上限约 3.996。原有 ISO RGB 和 ISO 单通道路径均能读回所选的 8 或 10 位。

`Sources/PhotonsExport/GainMapHEIC.swift` 仅对请求 10 位的 Apple HEIC 调用 `writeHEIF10Representation`，复用色彩空间、质量、MakerNote、增益图和写入后的 XMP 合并逻辑。8 位仍使用原接口。位深选择指主图，辅助增益图仍为 8 位。已导出的旧文件需从原图重新导出。

- `Tests/PhotonsExportTests/SocialMediaSliceTests.swift` 新增 `testAppleHEICPreservesRequestedDepthInPhotosAndEverySlice`。修改前普通照片、第一片和无高光的第二片请求 10 位均读成 8 位，文件属性和解码位深共 6 个断言失败。修改后单独复测通过，覆盖 8/10 位主图、Display P3、半尺寸 Apple 增益图和亮度上限。
- `Tests/PhotonsExportTests/ExportMetadataTests.swift` 将 Apple HEIC 的元数据回读扩展到两种位深，检查合并 XMP 后的主图位深、相机信息和 HDR 亮度上限。
- 本轮以 `PHOTONS_LANGUAGE=zh-Hans PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" swift test --disable-automatic-resolution --filter 'SocialMediaSliceTests|HDRFormatTests|HDRGainMapTests|ExportMetadataTests'` 运行 57 项，56 项通过，无跳过。唯一失败的 `HDRGainMapTests.testAppleGainMapCarriesHeadroomAndTMap` 使用 8 位全尺寸增益图，重建 PSNR 为 39.1977328 dB，低于测试要求的 40 dB。本次改动前用 `xcrun xctest -XCTest PhotonsExportTests.HDRGainMapTests/testAppleGainMapCarriesHeadroomAndTMap .build/debug/PhotonsExportTests.xctest` 复现相同数值，未放宽阈值。
- iPad Pro 11 英寸 M5 模拟器，`xcodebuild test` 使用 Photons iPad Preview、Debug、Studio.xcconfig，选择 `IPadEngineTests` 的 `testSliceOutputSettingsRespectContainerAndDepth` 和 `testSliceExportWritesHDRAndSDRGroupsAndProtectsCancelledReplacement`，2 项通过，无跳过。未在 iPad 真机或其他 macOS 版本回读 Apple 10 位文件。
- `git diff --cached --check` 通过。回退前先回退 HEIF-02，避免自动套用可能降位的旧编码器。无需更改图库或旧文件。

## HEIF-02　Mac 切片窗口沿用普通照片的编码设置

依赖 HEIF-01（`78c6c21d`）。旧版对比截图中「格式」为 JPEG，示例名以 .jpg 结尾，只有 8 位。实测手动选 HEIC 后原界面已经能显示 8 和 10 位。差异出在打开窗口时切片固定从 JPEG 开始，普通照片会根据预览模式读取相应的导出草稿。旧切片只切换 HDR 开关，改用 SDR JPEG 时还会丢失之前的 HEIC 位深。

- `Sources/PhotonsUI/ExportDraftPersistence.swift` 在内存中复制普通导出的主草稿和 HDR/SDR 两组设置，每次打开表单使用独立副本。复用照片导出本来的优先顺序，同模式的主草稿优先于上次换档时留下的旧值。没有草稿时使用普通导出的工厂设置，含 HEIC 8 位。已明确选择 JPEG 或 HEIC 8 位的草稿继续生效。
- `Sources/PhotonsUI/ExportSheet.swift` 和 `SocialMediaSliceWindow.swift` 复用普通照片的 HDR/SDR 切换逻辑，继承格式、质量、TIFF 压缩、色域、位深、色调映射及 HDR 参数。切片在当前窗口内分别保留两档，确认后沿用，取消不影响已确认的设置。没有引入普通导出的目录、文件名、缩放、PPI、元数据、XMP、水印或线性 DNG。不会写回照片草稿。用户主动载入命名预设的行为保持不变。`README.md` 补充选择方式。
- `Tests/PhotonsUITests/SocialMediaSliceWindowTests.swift` 测试主草稿 10 位与旧 HDR 档 8 位并存、两档切换与取消、隐私和保存目录隔离，以及 8/10 位命名预设、PQ/HLG 位深锁定。实际表单先选 JPEG 再选 HEIC，导出并读回每张 1800 × 2400 的 Apple HDR HEIC 10 位切片和 SDR PNG 16 位切片。首轮测试目录的 URL 缺少末尾斜线，修正测试用目录标记后复测。
- 本轮用与 HEIF-01 相同的语言和 RAW 测试环境运行 `swift test --disable-automatic-resolution --filter 'SocialMediaSliceWindowTests|ExportSheetModelTests|ExportSheetDraftPersistenceTests|OutputModeAndLibraryTests|ExportSizeAndWatermarkTests'`，47 项全部通过，无跳过。检查了两种模式的实际窗口截图。该项只改 Mac 界面，回退恢复原切片初始值，不影响 HEIF-01 的编码修复、图库和普通照片草稿。
- 本机额外验证使用独立目录 `local/slice-heif/paired`，以只读方式打开反馈中的全景 DNG，按中性显影和普通导出的已存编码设置运行 Mac 切片窗口模型。初始表单自动选中 HEIC、10 位、Display P3、85% 和 Apple 半尺寸增益图。手动将输出改到测试目录，确认后 ImageIO 逐张回读，3 张 3000 × 4000 切片主图属性和解码均为 10 位，Apple 增益图 1500 × 2000，Core Image 读到的亮度上限均为 1.62987。原目录文件未写入。
- 同一 DNG 经普通照片渲染与编码，长边设为 4104。中性显影的线性峰值 0.740，触发普通导出的原有 SDR 回退，结果为 10 位 P3，无增益图。只在内存中将曝光提高 2 EV 后，峰值 2.959，按现有算法提示亮度上限裁至 1.646，结果为 10 位 P3，带 2052 × 961 的 Apple 增益图，回读亮度上限 1.64571。未复刻用户的图库编辑。普通照片保留原有低亮度回退，切片仍会给暗片写入全组共用的增益图。未覆盖其他操作系统。测试原片、文件和临时探针未纳入提交。`git diff --cached --check` 通过。

## HEIF-03　统一格式菜单的显示名称

`Sources/PhotonsUI/ExportSheet.swift` 将 Mac 普通照片和切片共用的 HEIC 菜单项显示为「HEIF (HEIC)」，方便按 HEIF 查找。保留 `heic` 格式标识、编码器筛选、预设和 .heic 扩展名。同步 `README.md` 和 `Tests/PhotonsUITests/ExportSheetTruncationTests.swift` 的文本宽度用例。独立于前两项，可单独回退，已有文件及其关联不变。

- 本轮同一测试环境下运行 `swift test --disable-automatic-resolution --filter 'ExportSheetTruncationTests|ExportSheetModelTests|ExportSizeAndWatermarkTests|SocialMediaSliceWindowTests/testSlice'`，41 项全部通过，无跳过。`git diff --cached --check` 通过。
- 在 Mac 实际渲染中英文普通导出与切片表单。四张截图的 HEIF (HEIC) 菜单均完整显示，增益图选项下可见 8 位和 10 位，当前草稿选中 10 位。中文普通照片和切片的截图在本机 `local/slice-heif/final`，不进仓库。英文普通照片的尺寸行另有文字重叠，英文目录等长标签会省略，均未改动。未测试其他系统版本或更改 iPad 菜单。
