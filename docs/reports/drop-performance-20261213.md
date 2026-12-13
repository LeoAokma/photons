# 照片拖放与性能审查 · 2026-12-13

起点为 `6eb15a07`，在 `codex/036-iq4-lcc-panorama` 分支工作。以下各节的编号对应提交标题开头，可用 `git log -1 --grep='^DROP-MAC '` 等命令定位。代码均为本次实现，无移植来源。测试结果仅指本轮执行。

## 实测摘要

下列计时是本机优化构建的独立步骤，均预热一次后取五次中位。处理器、温度、并发负载、画幅和文件编码都会影响实际收益。各行工作量不同，时间不能相加。没有拿用户图库作压测。

| 测量对象 | 优化前 | 优化后 | 结果核对 |
|---|---:|---:|---|
| 600 万像素，8 位抖动并编码 JPEG 到内存 | 85.54 ms | 47.06 ms | JPEG 字节哈希相同 |
| 同尺寸，生成半尺寸 ISO RGB 增益图 | 137.51 ms | 53.62 ms | 三种模式的增益图分别与原实现相同 |
| 1 万次缩略图键、路径、直方图标识 | 851.88 ms | 32.38 ms | 合并字节哈希相同 |
| 同一缩略图，68、180、68 像素三次请求 | 3 次解码 | 2 次解码 | 3 次交付，同尺寸同对象 |
| 100 个 4 KiB 预览连续写入 | 100 次目录扫描 | 1 次目录扫描 | 保留预算和最近使用顺序 |
| 200 个本地文件的书签保存与恢复 | 179.06 ms | 112.25 ms | 授权顺序及文件名一致 |
| 1 万行库，500 次引用查重未命中 | 126.83 ms | 0.74 ms | 实际查询计划使用已有索引 |

## 范围与依赖

- DROP-MAC 和 DROP-IPAD 分别负责两个工作区的拖放入口。Mac 按原位置引用，iPad 复制到本机图库。
- PERF-IMPORT 检查导入时的查重和授权，PERF-EXPORT 检查普通及 HDR 导出，PERF-CACHE 检查缓存命中和写入。各自按可独立回退的行为细分。均可在原导入、导出和缓存流程上验证。
- PERF-AUDIT 汇总上述验证、实际改动及尚未改动的候选项。计时区分单个步骤和完整工作流。

## DROP-MAC · `4c6857b3` · 访达照片导入

主窗口的 `WorkspaceRootView` 接收本地文件 URL，按图库支持的扩展名和普通文件类型筛选，去掉重复路径。不扫描拖入的目录，导入文件夹仍走 ⇧⌘I。未打开图库时先选库，已在导入或有工作区引导、模态面板时不接收新批次。沿用最近的去重选择、文件授权、后台导入、取消、首张选中与预览准备。菜单仍显示原面板。同步更新中英文引导、README、导入注释和 `ImportUITests`。可独立回退。

本次以 `PHOTONS_LANGUAGE=zh-Hans swift test --filter 'ImportUITests|ImportRootSelectionTests|IndependentImportTests|SourceAccessTests|FileAccessTests'` 运行 32 项，全部通过。初次 Release 编译过程中增加了同一路径重复拖入用例，较早编译的窗口代码仍处理三次并触发失败提示。加入路径去重后重新构建的 Debug 通过。覆盖实际 AppKit 拖板、临时图库和 JPEG。尚未手动跨窗口拖动、签名沙盒或外置卷验证。

## DROP-IPAD · `551c6ead` · 工作区拖放导入

本项独立实现 iPad 的 `MobilePhotoDrop`、`MobileWorkspaceView` 和 `MobileWorkspaceModel`，补充中英文引导、开发预览说明与 `IPadEngineTests`。拖到工作区时显示边框，优先请求 RAW 文件表示。系统临时文件在提供方回调内按项目隔离暂存，再交给原复制流程，完成、失败或取消后移除暂存目录。不同提供方的同名文件可共存。忙时拒绝新批次，单个失败计入汇总。回退此入口前需先撤销 DROP-IPAD-RAW。

本次 `xcodebuild test` 使用 Photons iPad Preview、11 英寸 iPad Pro M5 模拟器、iOS 27.2、关闭签名和 Boston 样片，以下 iPad 测试均沿用此配置。用 `xcresulttool get test-results summary` 核对 `testDroppedPhotosKeepBytesAndFolderWhenProviderFilesDisappear`、`testSingleLibraryFoldersPersistWithoutChangingOriginalsOrEdits`、`testImportDuplicatesRenderAndPersistentHistory` 共 3 项通过。验证文件 URL、临时 TIFF 的内容、同名、文件夹、去重及历史保留。未在真机从“照片”或云端跨应用拖动，实际提供的文件格式由来源应用决定。暂存需额外磁盘空间，取消时等当前提供方返回。

## PERF-IMPORT-GRANT · `84555377` · 批量授权

原 Mac 协调器为每个源文件读取和写入整份 UserDefaults。现在 `ImportCoordinator` 用 `FileAccessStore` 批量生成并一次合并书签，生成失败时不会只保存前半批。`ImportService` 读取一次快照，按文件、父目录逐级查找，最窄授权失效仍可回退。无权限扩大或数据迁移，独立于拖放。

沿用 DROP-MAC 的 Debug 命令，33 项全通过，包括 `FileAccessTests` 新增的同批重复路径、改名授权和失效书签回退。独立 `swiftc -O` 对比新旧 FileAccess.swift，200 个临时空文件，每轮新建隔离偏好域，保存并解析全部授权，预热 1 次后 5 次中位 179.06 → 112.25 ms。计时只覆盖文件授权。仍逐个生成书签，未实测沙盒与网络卷。

## PERF-IMPORT-QUERY · `c017fde4` · 引用导入查重

`CatalogAPI` 和 `ImportService` 按已确定的源根和相对路径使用现有索引，再检查 quick hash、大小、mtime 与实际 URL。旧查询对每次新文件未命中都扫全表。快速路径未命中仍用 SHA-256 判断重复、移动或新增。其他根或旧书签解析出的同文件可能从“未变”计为“重复”。复制模式维持原查询。图库无迁移，可独立回退。

`PHOTONS_LANGUAGE=zh-Hans swift test --filter 'PhotonsCatalogTests.CatalogTests|ImportRootSelectionTests|IndependentImportTests|SourceAccessTests|ImportUITests|MissingFilesTests'` 62 项全通过。新增测试验证实际 GRDB 查询计划和跨目录重复、原路径重导、内容变化。Python SQLite 3.37.2 内存库，按项目 assets 表构造 1 万行并设置 root、content_hash 索引，连续 500 次未命中，预热 1 轮后 5 轮中位 126.83 → 0.74 ms。仅测 SQL，计划从 SCAN assets 变为 SEARCH USING INDEX idx_assets_root。

## PERF-EXPORT-8 · `20b01afb` · 8 位抖动与编码

本项在共享 `PhotonsExport/Export.swift` 独立改动。原循环按每个通道反算坐标并重新混合两个噪声种子。新循环复用行和像素的哈希，按完整行最多分为四段，同步写入不同的 Data 区间，省去中间数组。小于 200 万像素用一段。没有改变噪声常量、舍入、编码器、画质和高位深路径。回退只恢复原量化循环。

本次 `swift test --filter 'ExportDitherTests|BatchExportTests|ExportSizeSampleTests|ExportFileSizeEstimateTests'` 实际执行三个测试类共 38 项，全通过。新增标量对照检查小图每个字节及大图奇数行分界。以下导出对比均在本机 arm64、Swift 6.4.2，以 `swiftc -O -whole-module-optimization` 编译新旧 PhotonsExport，预热一次取 5 次中位。合成 3000×2000 Display P3，RGB 通道取 `Float16(Float((i*73)%4096)/4095)`，i 为 RGBA 下标，alpha 为 1。抖动 8 位 CGImage 含读取 provider 数据 49.51 → 12.05 ms，内存 JPEG 编码（含量化，质量 0.9）85.54 → 47.06 ms，两项全量结果 SHA-256 分别相同。计时不含 RAW 解码、显影、文件写入和哈希，未测多批并行负载或真机功耗。

## PERF-EXPORT-HDR · `007f5c77` · HDR 增益图线性化

本项独立修改 `PhotonsExport/GainMapHEIC.swift` 的 GainMapPixels。对 Float16 的每种位模式预计算原 sRGB 曲线，运行时直接读取 Float，免去每像素三次重复计算。首次创建表后常驻 256 KiB，保留负值、非有限值处理及所有量化步骤，可独立回退。

同上 600 万像素样本，线性值取原数组 × 2，headroom 为 4，半尺寸增益图，计时仅含 GainMapPixels 初始化。ISO RGB 137.51 → 53.62 ms，ISO 单通道 105.62 → 34.18 ms，Apple 117.39 → 40.57 ms。每种新旧输出 SHA-256 一致。`swift test --filter 'GainMapInvalidPixelsTests|HDRGainMapTests|HDRFormatTests|HLGExactLookupTests'` 共 39 项，38 通过，1 失败。新增的 65,536 种输入逐位对照全部通过。Apple HEIC 重建测试 `testAppleGainMapCarriesHeadroomAndTMap` 为 39.19773279650591 dB，门槛 40 dB。用本轮优化前的 Release 二进制 `swift test -c release --skip-build --filter 'HDRGainMapTests/testAppleGainMapCarriesHeadroomAndTMap'` 复现完全相同的值，未修改画质或放宽断言。

## PERF-CACHE-KEY · `49eea482` · 预览、直方图和渲染键

本项独立修改 `PhotonsCore/Stage.swift` 的 KeyBuilder，直接输出小写十六进制，取代 32 次格式化。图库 `ThumbKey` 在初始化并归一化后仅生成一次摘要，`HistogramCache` 复用文件名，iPad `MobileEngine` 沿用原始字节生成相同路径。每个缩略图键多保存一份摘要字符串。原文件格式与版本未变，可独立回退。

本次 `swift build -c release --target PhotonsCatalog` 成功。优化编译前后各构造 1 万个 `preview("test-<序号>", .t2048)`，拼接 digest、relativePath 和直方图 recipe，预热 1 轮后 5 轮中位 851.88 → 32.38 ms，合并字节 SHA-256 相同。这里没有读图。新增 `ThumbnailCacheTests` 对照所有文件族、占位状态、UTF-8 和原 CryptoKit 格式。

`swift test --filter 'ThumbnailCacheTests|ThumbnailHDJPEGTests|HistogramCacheTests|ThumbFingerprintScope405Tests|CacheVersionTests|PhotonsCoreTests.WindowTests|PhotonsCoreTests.MaskTests'` 共 116 项，112 通过、1 跳过（未启用 PHOTONS_BENCH 的三蒙版帧预算）、3 失败。`ThumbFingerprintScope405Tests` 中中性、裁切旋转及去雾的三个固定哈希与现版本不符。以本次改动前的 Release 测试包 `swift test -c release --skip-build --filter ThumbFingerprintScope405Tests` 重跑，三条实际值及预期值逐字相同，未重写历史固定值。iPad 模拟器另跑 `testPairedPreviewCacheSurvivesToggleRestartAndInvalidatesEdits`、`testClearCacheKeepsLibraryOriginalsEditsFoldersAndProfiles`、`testLegacyPreviewIsRegeneratedAfterEngineUpgrade`、`testRAWControlDefaultsAndCapabilitiesSurvivePreviewCache`，4 项全通过。

## PERF-CACHE-DECODE · `651fa5a8` · 复用相同尺寸的缩略图解码

本项独立修改 Mac `ThumbnailProvider.deliver`。同一任务的订阅者本已共享磁盘读取，但仍分别解码。现在在解码前按完整键和确切显示尺寸再次查询内存，复用同一位图，回主线程仍校验缓存代次。只在有数据时复用，取消和失败不变。可独立回退。

新 `ThumbnailPQJPEGTests/testJoinedCellsShareOneDecodePerDisplaySize` 先在旧代码上确认 68、180、68 三个请求解码 3 次，改后同一张磁盘 PQ JPEG 读取 1 次、解码 2 次、交付 3 次，两个 68 像素请求得到相同对象。`swift test --filter 'ThumbnailPQJPEGTests/testJoinedCells|ThumbnailPQJPEGTests/testDecodeDownsamples|ThumbnailRefreshTests|PreviewCacheManagementTests|GridHistogramCacheTests|ThumbnailDisplaySize223Tests|ThumbnailServiceTests'` 42 项全通过。内存被淘汰或完全独立且同时开始的任务仍可能重解码。

## PERF-CACHE-IPAD · `ddd77abc` · 预览目录管理

本项独立修改 `MobileEngine` 和新增 `MobilePreviewDiskCache`。旧实现每写一个预览都遍历目录、获取属性、排序。现在引擎串行维护大小与读写时间，覆盖先扣旧值，超过 512 MiB 才从内存记录中选取最旧文件淘汰。首次写入、目录时间戳改变、清理或 I/O 失败后重新建立记录。无磁盘索引或迁移，可独立回退。同一引擎外绕过原子替换直接修改文件内容可能要到下次重建才反映，假定图库由当前引擎管理。

本次模拟器运行 PERF-CACHE-KEY 的 4 项及新增 `testDiskPreviewBudgetTracksOverwriteRecencyRestartAndExternalChanges`，5 项全通过。macOS 上 `swiftc -O` 使用旧循环和新实现，空目录连续原子写入 100 个 4 KiB 文件，扫描次数 100 → 1，预热后 5 轮中位 29.93 → 17.76 ms。只测本机文件操作，不代表实体 iPad 的读图速度。

## PERF-IMPORT-IPAD · `a69512dc` · 大批量入库后的照片列表

iPad `MobileEngine.photos` 原先沿用默认 200 行查询上限，且每张照片都单独查询源根。现在读取所有可见记录，对复制管理的文件一次读根并拼接库内路径，引用文件仍通过原授权逻辑。排序及堆叠过滤不变，无迁移，独立可回退。

`IPadEngineTests.testLibraryShowsEveryManagedPhotoBeyondFirstTwoHundred` 实际导入 205 个 PNG，移除临时来源，重新打开测试库。旧实现只显示 200，修改后 205 个 ID 全部匹配，原片可读、自然排序正确。模拟器同时跑 DROP-IPAD 的 3 项，共 4 项通过。查询源根从每张一次降至正常复制图库每次刷新一次，未测十万张的内存，完整列表仍按总数占用内存。

## PERF-IMPORT-FOLDER · `70b20b1d` · iPad 文件夹归档

本项使用原有 `ImportSummary.addedAssetIDs`，无需依赖列表修复 PERF-IMPORT-IPAD。`MobileEngine` 到 `MobileLibraryFolders` 的导入归档原先比较导入前后的整库列表，随后手动移动逻辑又读取一次整库。现在直接写入本批新增 ID，空批次不写，仍检查目标文件夹，保留手动移动的有效性检查。可独立回退。

本次模拟器 `testFolderImportAssignsOnlyNewIDsAndLeavesDuplicatesInPlace`、205 张列表回归和 DROP-IPAD 三项共 5 项通过。验证混合批次、允许独立副本和纯重复批次均不会改动旧照片分组。归档阶段的整库枚举排序从 3 次降至 0，完成后的正常界面刷新仍在。文件夹索引仍整份原子写入，未测大索引下的写入延迟。

## DROP-IPAD-RAW · `66844364` · 拖放原片后缀

依赖 DROP-IPAD `551c6ead`。复核发现 DNG、CR3、NEF 等均属 RAW，只比较大类会把来源应用建议的 CR3 后缀套到实际提供的 DNG。`MobilePhotoDrop` 现在只从建议名取文件主名，扩展名使用交付文件的支持后缀或其类型声明。先回退本项再回退 DROP-IPAD。

模拟器用 `testDroppedDNGKeepsDeliveredExtensionDespiteCameraSuggestedName` 检查建议名为 camera.CR3 的 converted.dng 暂存为 camera.dng，字节相同。此测试只模拟命名和传输。另跑既有同名 TIFF 拖放和 `testDNGCatalogUsesFullSizeAndRepairsLegacyPreviewDimensions`，共 3 项通过。未测试实际相机应用跨应用拖放。

## PERF-AUDIT · 整体验证及下一轮优先级

报告依赖以上提交及验证。仅包含记录，可单独回退。用 `git log -1 --grep='^PERF-AUDIT '` 定位报告提交。未修改版本、签名或分发配置。

### 综合复测

- Mac Release 重新构建成功。第一次综合运行 299 项通过、1 项性能测试跳过、4 项失败。随后启用性能测试，使用同一 Release 测试包运行 304 项，300 项通过，4 项失败，无跳过。比对优化前的单独复测日志，4 条失败断言及实际值一致。包括 Apple 增益图重建未达门槛和 3 个历史缩略图指纹。所有本轮新增用例均通过。两条命令都因上述失败返回非零。
- GPU 交互基准在本机 410 万像素三蒙版的羽化模式下中位 4.11 ms、P95 4.67 ms，叠加细化后中位 7.92 ms、P95 9.80 ms。1:1 平移窗口路径中位 1.62 ms。以上仅是本轮测得的渲染时间，没有宣称交互帧率提升。
- iPad 全套 `IPadEngineTests` 在文件扩展名复核前执行 53 项，49 项通过，4 项跳过。未提供本地大幅 RAW、Boston 六张样片和真实 RAW 工作流样片，相关四个可选用例为 `testOptionalLargeRAWZoomRendersBoundedDetailsAndReusesDecode`、`testOptionalOversizedRAWThrowsBeforeMetalAllocation`、`testOptionalBostonSixFrameTone`、`testOptionalRealRAWWorkflow`。后续 DROP-IPAD-RAW 的三项专项回归全部通过，与前述覆盖有重合。
- 验证覆盖代码入口和临时图库。没有实际拖放到 Dock 图标、操作已安装版本、跨应用真人手势或真机测试。Mac 支持访达提供的文件 URL，不接收只有内存图片或文件承诺的拖放。iPad 依赖提供方导出的图像文件或可访问的文件 URL。文件夹仍用原文件选择器。

```sh
suite='ImportUITests|ImportRootSelectionTests|IndependentImportTests|SourceAccessTests|FileAccessTests|PhotonsCatalogTests.CatalogTests|MissingFilesTests|ExportDitherTests|BatchExportTests|ExportFileSizeEstimateTests|GainMapInvalidPixelsTests|HDRGainMapTests|HDRFormatTests|HLGExactLookupTests|ThumbnailCacheTests|ThumbnailHDJPEGTests|HistogramCacheTests|ThumbFingerprintScope405Tests|CacheVersionTests|PhotonsCoreTests.WindowTests|PhotonsCoreTests.MaskTests|ThumbnailPQJPEGTests/testJoinedCells|ThumbnailPQJPEGTests/testDecodeDownsamples|ThumbnailRefreshTests|PreviewCacheManagementTests|GridHistogramCacheTests|ThumbnailDisplaySize223Tests|ThumbnailServiceTests|WorkspaceGuideTests'
PHOTONS_LANGUAGE=zh-Hans swift test -c release --filter "$suite"
PHOTONS_BENCH=1 PHOTONS_LANGUAGE=zh-Hans swift test -c release --skip-build --filter "$suite"

xcodebuild -project Apps/iPad/PhotonsIPad.xcodeproj -scheme 'Photons iPad Preview' \
  -derivedDataPath .build/ipad -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' \
  -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO PHOTONS_INCLUDE_BOSTON_SAMPLES=NO \
  -only-testing:PhotonsIPadTests/IPadEngineTests test
```

### 仍值得测量的算法和工程问题

按影响频率、复杂度与改动画质的风险排列。除另有实测数据外，下表为静态审查发现，没有将估计节省计入收益。

| 优先级和路径 | 观察 | 后续验证方法 |
|---|---|---|
| 高 · 大图库选片 | `BrowserPaneController.updateSelectionAndActive` 遍历所有行，`AssetGridController` 和 `FilmstripController.refreshVisibleThumbnails` 对可见项逐个全表查 ID。 | 只更新已实例化行，优先核对当前索引的 ID，列表重排才回退。用 1 万和 10 万张同可见数的图库测单选、跨段多选和连续滚动，核对锚点及复用单元格。 |
| 高 · 导入后首屏 | `CatalogSession.prepareImportedPreviews` 在主线程逐个查 asset，再解析源根。Mac 拖放仍同步检查文件类型和生成书签。iPad 全量列表还会读入无需显示的编辑 JSON。 | 批量查 ID 和源根，iPad 投影出列表必需的列。对本机盘及外置卷分阶段测放手到进度、到首图、到首屏的 P50/P95，检查书签恢复、取消与 IIQ 注册。 |
| 高 · 批量输出冲突 | `BatchExport.exportOne` 和 `PanoramaJob.run` 在得知目标文件已存在且用户选择跳过之前就可能完成渲染或解码。 | 提前无副作用地预检路径，保持写入前的最终冲突判断。用全命中、半命中、同名并发和取消覆盖，记录实际渲染次数与结果列表。 |
| 中 · 全景配准 | 11 英寸模拟器 Debug 跑 `testPanoramaZoomKeepsLowResolutionPreviewWithoutReadingSources` 时，对测试进程做 2 秒采样。该时间段 125 个分析栈样本中 121 个在配准，82 个落在 `TranslationRegistration.correspondences` 的描述子距离计算处。 | 优先测部分平方距离已超过次优值时提前终止。用 Release 核对胜者、次优、平局顺序、控制点、偏移及置信度。采样区间仅覆盖分析阶段，不代表整次缩放或真机占比。 |
| 中 · HDR 与全景尺寸 | `GainMapHEIC.resolvedHeadroom` 手动设置也计算粗峰值。Mac 全景先合成再缩放，预先降采样可能改变拼接缝与细节。 | 先测试手动余量跳过粗峰值的字节一致性。对小尺寸全景比较峰值内存、边缘、接缝、裁切坐标和线性 DNG。 |
| 中 · 编辑持久化及 LCC | `Develop.saveDevelop` 每次读取该照片全部历史 JSON。`LCCPositionSolver.search` 对每个候选多次求中位并排序残差。 | 将历史读取限制在活动窗口，验证压缩与撤销重做分支。用可回退的选择算法测试中位数及残差截取，同时核对求解坐标和误差。 |
| 中 · 复制导入及存储 | 复制模式仍有 quick hash 无索引查找，同名目标存在时 `ImportService.materialise` 还会重新计算输入文件的完整哈希。iPad 重新扫描后如需一次大量淘汰，重复查找最旧项的代价会增加。 | 先测大批同名 RAW 和冷启动超额缓存。验证源文件变动、断电恢复及旧图库兼容性后，再决定是否复用文件摘要、增加索引或改用批量淘汰。 |

本地复核材料留在忽略目录 `local/drop-perf-1213/`，包含构建日志、对比脚本、模拟器结果摘要与采样。该目录不参与提交。可用各节命令和输入描述复核，未上传照片或发布程序。
