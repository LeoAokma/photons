# Mac 社交媒体切片导出选项

基线为 `299502f8`。需求来自当前对话，无外部移植、PR 或 issue。用 `git log --oneline --grep='^SLICE-0'` 可查各提交。按 SLICE-02、SLICE-01 的顺序回退代码，已导出的文件不受回退影响。

| 编号 | 可独立验收的改动 | 依赖 | 提交 |
| --- | --- | --- | --- |
| SLICE-01 | 按常规导出预设写出整组切片，跨格式替换时保留无关文件 | 基线 | `cc7e3131` |
| SLICE-02 | 从切片窗口打开常规导出选项，选择父目录、格式和动态范围后确认 | SLICE-01 | 本节所在提交 `SLICE-02` |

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

## SLICE-02　导出前选择格式、动态范围及父文件夹

依赖 SLICE-01（`cc7e3131`）。原切片窗口单列 JPEG 质量和 HDR/SDR，点击导出就开始写入。现在「仅导出当前照片…」和「导出所选…」都先打开常规导出表单。取消不创建目录，不改本次切片设置。首次打开保留切片原有的 JPEG、95% 质量和可用时默认 HDR，同一切片窗口后续沿用已确认的选项。常规照片的导出草稿独立保留。

- `PhotonsUI/ExportSheet.swift` 复用普通导出窗口、预设、格式、色彩、位深、PPI、元数据、HDR 类型和水印。切片专用 HDR/SDR 分段控件随格式限制可选项，质量仅在可调时显示。显示照片数、切片总数和单片尺寸，按全部切片估算容量。载入预设时保留父文件夹，不套用第二次缩放、子文件夹模板、命名和单文件冲突规则。
- `PhotonsUI/SocialMediaSliceWindow.swift` 保留方向、切片分辨率、降采样、白框和预览。打开表单时固定当前照片或所选照片的构图，切换 HDR/SDR 时用缓存画面更新预览。沿用切片的订阅权限，在表单内确认后才检查和写入整组文件。支持取消任务及在 Finder 中显示完成的输出。
- 默认使用各自原片目录，也可选择整批共用的父文件夹。表单预览第一张的相对路径，如 `slice_pano/pano_slice_001.png`。写入期间保留各父文件夹的访问权限。两张同名原片指向同一目标时可直接在表单改位置。发现已有目录会再次询问，取消替换返回选项框。
- `PhotonsLocalization/Resources/{en,zh-Hans}.json`、`README.md` 同步两种语言的界面文案和中文用法。`PhotonsUITests/SocialMediaSliceWindowTests.swift` 使用真实 AppKit 表单、临时文件夹及 ImageIO 回读。`PhotonsUITests/ExportSizeAndWatermarkTests.swift` 检查控件、预设、尺寸、路径示例及估算。

### 本次验证

以 `PHOTONS_LANGUAGE=zh-Hans`、`PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng"` 运行 `swift test --disable-automatic-resolution`。以下均为本次实测，同一用例的多轮结果不累加。

- `--filter 'SocialMediaSliceWindowTests|ExportSizeAndWatermarkTests'` 两轮各 12 项全部通过。检查了当前照片与批量选择、取消、重名处理、取消替换后再次确认、保留其他文件及逐张白框。回读的 HDR HEIC 和 16 位 SDR PNG 均为 1800 × 2400、Display P3。核对窗口截图后修正了首个数字框自动获得焦点时读数滞留的问题，增加读数与无质量选项两种断言。
- 扩大范围使用 `--filter 'SocialMediaSliceWindowTests|ExportSheet|ExportSizeAndWatermarkTests|ExportSliderRow|PhotonsSubscriptionTests|FileAccessTests'`。首轮 124 项中 121 项通过，3 项失败，无跳过。常规导出文案测试无法从条件键识别「存到」，已改成两个明确的本地化调用，单独复测 `ExportSheetTruncationTests/testTheTableStillMatchesTheSource` 通过。
- 另外两项为 `ExportSheetLayout288Tests/testQualityIsShownAsPercentAndWritesTheStoredFraction` 与 `ExportSliderRowTests/testQualityAndOpacityWriteThroughTheSharedNumberField`。本机 AppKit 测试窗口中 `currentEditor()` 返回空。用 `git archive 299502f8` 在 `.build/slice-export/ui-baseline-299502f8` 还原改动前的界面、导出、本地化、相关测试与窗口工具，配合其余未改动模块和本地 GRDB，单独运行相同的两项测试，均在同一位置失败。未放宽这些断言。
- 最终复测在上述扩大范围的命令上增加 `PHOTONS_SLICE_PHOTO="$PWD/Tests/Fixtures/small-rggb.dng"`，实际从 RAW 读入并回读两种输出。119 项界面测试中 117 项通过，5 项文件访问测试均通过。共 122/124 通过，无跳过，仅上述两项键盘输入测试失败。切片窗口 5 项、尺寸和水印 7 项全部通过。以 `PHOTONS_SLICE_SCREENSHOT` 与 `PHOTONS_SLICE_OPTIONS_SCREENSHOT` 指向构建目录，检查了中文切片窗口、HDR 和 SDR 选项截图。
- `swift build --disable-automatic-resolution --product Photons` 通过，SwiftPM 对未处理的 `Sources/PhotonsExtensions/README.md` 有警告。用 Python 读取两份 JSON，比对 63 个 `slices.` 键和占位符，全部匹配。`git diff --cached --check` 通过。
- 覆盖范围限于本机 Mac 构建和上述定向测试。表单测试通过授权后的回调触发写入，未实际购买、在签名沙盒中手动选择目录或验证 macOS 14.x。未执行全工程测试，未安装或发布。回退本提交会恢复原切片窗口，SLICE-01 兼容原调用。
