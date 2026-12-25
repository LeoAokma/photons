# 普通照片和社交媒体切片的 HDR HEIF 导出

基线为 `fb812098`。本次用户反馈切片没有 10 位选项，要求与普通照片导出对齐。以下改动来自本次排查，无外部移植、PR 或 issue。用 `git log --oneline --grep='^HEIF-0'` 可查对应提交。

| 编号 | 行为 | 依赖 | 提交 |
| --- | --- | --- | --- |
| HEIF-01 | Apple 增益图 HEIC 的主图按请求写入 8 或 10 位 | 基线 | 本节所在提交 |
| HEIF-02 | Mac 切片沿用普通照片导出的编码设置 | HEIF-01 | 待验证 |
| HEIF-03 | 格式菜单标明 HEIF 和 HEIC 的关系 | 独立 | 待验证 |

## HEIF-01　普通照片和切片共用的 Apple 增益图编码器

在 macOS 27.3 用 Display P3 和半尺寸 Apple 增益图复现。旧版将 10 位数据放在 16 位缓冲区中，调用 Core Image 常规 HEIF 写入接口，生成的主图只有 8 位。独立探针使用同一幅渐变图，RGBA16 和 RGBAh 两种输入均读回 8 位。改用专用接口后，主图属性和解码的每通道位数均为 10，Apple 辅助图仍存在，读回亮度上限约 3.996。原有 ISO RGB 和 ISO 单通道路径均能读回所选的 8 或 10 位。

`Sources/PhotonsExport/GainMapHEIC.swift` 仅对请求 10 位的 Apple HEIC 调用 `writeHEIF10Representation`，复用色彩空间、质量、MakerNote、增益图和写入后的 XMP 合并逻辑。8 位仍使用原接口。位深选择指主图，辅助增益图仍为 8 位。已导出的旧文件需从原图重新导出。

- `Tests/PhotonsExportTests/SocialMediaSliceTests.swift` 新增 `testAppleHEICPreservesRequestedDepthInPhotosAndEverySlice`。修改前普通照片、第一片和无高光的第二片请求 10 位均读成 8 位，文件属性和解码位深共 6 个断言失败。修改后单独复测通过，覆盖 8/10 位主图、Display P3、半尺寸 Apple 增益图和亮度上限。
- `Tests/PhotonsExportTests/ExportMetadataTests.swift` 将 Apple HEIC 的元数据回读扩展到两种位深，检查合并 XMP 后的主图位深、相机信息和 HDR 亮度上限。
- 本轮以 `PHOTONS_LANGUAGE=zh-Hans PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" swift test --disable-automatic-resolution --filter 'SocialMediaSliceTests|HDRFormatTests|HDRGainMapTests|ExportMetadataTests'` 运行 57 项，56 项通过，无跳过。唯一失败的 `HDRGainMapTests.testAppleGainMapCarriesHeadroomAndTMap` 使用 8 位全尺寸增益图，重建 PSNR 为 39.1977328 dB，低于测试要求的 40 dB。本次改动前用 `xcrun xctest -XCTest PhotonsExportTests.HDRGainMapTests/testAppleGainMapCarriesHeadroomAndTMap .build/debug/PhotonsExportTests.xctest` 复现相同数值，未放宽阈值。
- iPad Pro 11 英寸 M5 模拟器，`xcodebuild test` 使用 Photons iPad Preview、Debug、Studio.xcconfig，选择 `IPadEngineTests` 的 `testSliceOutputSettingsRespectContainerAndDepth` 和 `testSliceExportWritesHDRAndSDRGroupsAndProtectsCancelledReplacement`，2 项通过，无跳过。未在 iPad 真机或其他 macOS 版本回读 Apple 10 位文件。
- `git diff --cached --check` 通过。回退前先回退 HEIF-02，避免自动套用可能降位的旧编码器。无需更改图库或旧文件。
