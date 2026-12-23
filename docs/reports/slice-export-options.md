# Mac 社交媒体切片导出选项

基线为 `299502f8`。需求来自当前对话，无外部移植、PR 或 issue。用 `git log --oneline --grep='^SLICE-0'` 可查各提交。按 SLICE-02、SLICE-01 的顺序回退代码，已导出的文件不受回退影响。

| 编号 | 可独立验收的改动 | 依赖 | 提交 |
| --- | --- | --- | --- |
| SLICE-01 | 按常规导出预设写出整组切片，跨格式替换时保留无关文件 | 基线 | 本节所在提交 `SLICE-01` |
| SLICE-02 | 从切片窗口打开常规导出选项，选择父目录、格式和动态范围后确认 | SLICE-01 | 待实现 |

## SLICE-01　切片编码与分组写入

原先文件名和两个编码分支都固定为 JPEG，质量不能低于 60。现在 `PhotonsExport/SocialMediaSlices.swift` 使用 `ExportPreset` 决定位深、色域、质量、TIFF 压缩、HDR 类型和文件扩展名。整图缩放及锐化后统一做色调映射。增益图切片共用亮度上限，暗片也写入增益图。PQ 和 HLG 使用线性图像。旧的 JPEG 调用和清单仍可读取。

- `PhotonsExport/BatchExport.swift` 提取普通导出的元数据、XMP 及水印处理，供切片逐张编码时使用。切片按每张的实际大小写出，默认不复制原片元数据。PQ 和 HLG 的水印作用于线性图像。普通导出的处理顺序不变。
- 每组仍在临时目录写完后整体替换。`slices.json` 记录导出预设、切片和独立 XMP 文件。替换时只认旧清单里同一原文件名、三位序号、已知扩展名的切片及其已登记的 XMP。保留用户其他文件，取消时丢弃尚未完成的组。
- `PhotonsLocalization/Resources/{en,zh-Hans}.json` 更新参数错误提示。`PhotonsExportTests/SocialMediaSliceTests.swift` 覆盖旧清单、按本机编码器枚举的格式和 HDR 类型、位深与尺寸回读、暗片、跨格式清理、PPI、XMP 和取消保护。
- 首轮测试发现关闭元数据且不设 PPI 时，JPEG 增益图无法与显式空 EXIF 标记一起写入。切片在该模式仅传入空白的输出元数据上下文，由编码器设置切片尺寸等结构信息。小图回读复测通过。
- 本轮以 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter PhotonsExportTests` 运行 204 项，202 项通过，2 项失败，无跳过。10 项切片测试均通过。随后收紧替换逻辑，同名的外部 XMP 或目录将阻止整组替换，并增加 PQ/HLG 色彩配置和外部 XMP 的回读检查。
- 两项失败均已独立复现。用 `git archive 299502f8` 提取原有导出、本地化模块和测试，配合未改动的依赖在 `.build/slice-export/baseline-299502f8` 的精简 Swift 包中单测。`HDRGainMapTests/testAppleGainMapCarriesHeadroomAndTMap` 在两版均为 39.1977 dB，低于 40 dB。`WatermarkTests/testEmptyWatermarkIsByteIdenticalToTheUntouchedEncoderPath` 两版均得到 `a271f367…`，与测试固定的 `88ef73df…` 不同。每版批量导出与其直接编码的文件均一致。未改动测试基准。
- 限制包括未验证 macOS 14.x、iPad 及全部工程测试。AVIF 的 Apple 增益图请求依照常规导出使用 ISO RGB，需要 macOS 15 及以上。此提交提供编码能力，窗口交互在 SLICE-02 接入。
- 最终复测同上环境变量及参数，改为 `--filter SocialMediaSliceTests`，10 项全部通过，无跳过。`git diff --cached --check` 通过。
