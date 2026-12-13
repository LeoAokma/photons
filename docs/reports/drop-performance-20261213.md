# 照片拖放与性能审查 · 2026-12-13

起点为 `6eb15a07`，在 `codex/036-iq4-lcc-panorama` 分支工作。以下各节的编号对应提交标题开头，可用 `git log -1 --grep='^DROP-MAC '` 等命令定位。代码均为本次实现，无移植来源。测试结果仅指本轮执行。

## 范围与依赖

- DROP-MAC 和 DROP-IPAD 分别负责两个工作区的拖放入口。Mac 按原位置引用，iPad 复制到本机图库。
- PERF-IMPORT 检查导入时的查重和授权，PERF-EXPORT 检查普通及 HDR 导出，PERF-CACHE 检查缓存命中和写入。各自按可独立回退的行为细分。均可在原导入、导出和缓存流程上验证。
- PERF-AUDIT 汇总上述验证、实际改动及尚未改动的候选项。计时区分单个步骤和完整工作流。

## DROP-MAC · 访达照片导入

主窗口的 `WorkspaceRootView` 接收本地文件 URL，按图库支持的扩展名和普通文件类型筛选，去掉重复路径。不扫描拖入的目录，导入文件夹仍走 ⇧⌘I。未打开图库时先选库，已在导入或有工作区引导、模态面板时不接收新批次。沿用最近的去重选择、文件授权、后台导入、取消、首张选中与预览准备。菜单仍显示原面板。同步更新中英文引导、README、导入注释和 `ImportUITests`。可独立回退。

本次以 `PHOTONS_LANGUAGE=zh-Hans swift test --filter 'ImportUITests|ImportRootSelectionTests|IndependentImportTests|SourceAccessTests|FileAccessTests'` 运行 32 项，全部通过。初次 Release 编译过程中增加了同一路径重复拖入用例，较早编译的窗口代码仍处理三次并触发失败提示。加入路径去重后重新构建的 Debug 通过。覆盖实际 AppKit 拖板、临时图库和 JPEG。尚未手动跨窗口拖动、签名沙盒或外置卷验证。

## DROP-IPAD · 工作区拖放导入

Mac 入口提交为 `4c6857b3`。本项独立实现 iPad 的 `MobilePhotoDrop`、`MobileWorkspaceView` 和 `MobileWorkspaceModel`，补充中英文引导、开发预览说明与 `IPadEngineTests`。拖到工作区时显示边框，优先请求 RAW 文件表示。系统临时文件在提供方回调内按项目隔离暂存，再交给原复制流程，完成、失败或取消后移除暂存目录。不同提供方的同名文件可共存。忙时拒绝新批次，单个失败计入汇总。可独立回退。

本次 `xcodebuild test` 使用 Photons iPad Preview、11 英寸 iPad Pro M5 模拟器、iOS 27.2、关闭签名和 Boston 样片，以下 iPad 测试均沿用此配置。用 `xcresulttool get test-results summary` 核对 `testDroppedPhotosKeepBytesAndFolderWhenProviderFilesDisappear`、`testSingleLibraryFoldersPersistWithoutChangingOriginalsOrEdits`、`testImportDuplicatesRenderAndPersistentHistory` 共 3 项通过。验证文件 URL、临时 TIFF 的内容、同名、文件夹、去重及历史保留。未在真机从“照片”或云端跨应用拖动，实际提供的文件格式由来源应用决定。暂存需额外磁盘空间，取消时等当前提供方返回。

## PERF-IMPORT-GRANT · 批量授权

DROP-IPAD 的提交为 `551c6ead`。原 Mac 协调器为每个源文件读取和写入整份 UserDefaults。现在 `ImportCoordinator` 用 `FileAccessStore` 批量生成并一次合并书签，生成失败时不会只保存前半批。`ImportService` 读取一次快照，按文件、父目录逐级查找，最窄授权失效仍可回退。无权限扩大或数据迁移，独立于拖放。

沿用 DROP-MAC 的 Debug 命令，33 项全通过，包括 `FileAccessTests` 新增的同批重名路径、改名授权和失效书签回退。独立 `swiftc -O` 对比新旧 FileAccess.swift，200 个临时空文件，每轮新建隔离偏好域，保存并解析全部授权，预热 1 次后 5 次中位 179.06 → 112.25 ms。不是整批导入耗时。仍逐个生成书签，未实测沙盒与网络卷。

## PERF-IMPORT-QUERY · 引用导入查重

授权提交为 `84555377`。本项不依赖该修改。`CatalogAPI` 和 `ImportService` 按已确定的源根和相对路径使用现有索引，再检查 quick hash、大小、mtime 与实际 URL。旧查询对每次新文件未命中都扫全表。快速路径未命中仍用 SHA-256 判断重复、移动或新增。其他根或旧书签解析出的同文件可能从“未变”计为“重复”。复制模式维持原查询。图库无迁移，可独立回退。

`PHOTONS_LANGUAGE=zh-Hans swift test --filter 'PhotonsCatalogTests.CatalogTests|ImportRootSelectionTests|IndependentImportTests|SourceAccessTests|ImportUITests|MissingFilesTests'` 62 项全通过。新增测试验证实际 GRDB 查询计划和跨目录重复、原路径重导、内容变化。Python SQLite 3.37.2 内存库，按项目 assets 表构造 1 万行并设置 root、content_hash 索引，连续 500 次未命中，预热 1 轮后 5 轮中位 126.83 → 0.74 ms。仅测 SQL，计划从 SCAN assets 变为 SEARCH USING INDEX idx_assets_root。

## PERF-EXPORT-8 · 8 位抖动与编码

查重提交为 `c017fde4`。本项在共享 `PhotonsExport/Export.swift` 独立改动。原循环按每个通道反算坐标并重新混合两个噪声种子。新循环复用行和像素的哈希，按完整行最多分为四段，同步写入不同的 Data 区间，省去中间数组。小于 200 万像素用一段。没有改变噪声常量、舍入、编码器、画质和高位深路径。回退只恢复原量化循环。

本次 `swift test --filter 'ExportDitherTests|BatchExportTests|ExportSizeSampleTests|ExportFileSizeEstimateTests'` 实际执行三个测试类共 38 项，全通过。新增标量对照检查小图每个字节及大图奇数行分界。以下导出对比均在本机 arm64、Swift 6.4.2，以 `swiftc -O -whole-module-optimization` 编译新旧 PhotonsExport，预热一次取 5 次中位。合成 3000×2000 Display P3，RGB 通道取 `Float16(Float((i*73)%4096)/4095)`，i 为 RGBA 下标，alpha 为 1。抖动 8 位 CGImage 含读取 provider 数据 49.51 → 12.05 ms，内存 JPEG 编码（含量化，质量 0.9）85.54 → 47.06 ms，两项全量结果 SHA-256 分别相同。计时不含 RAW 解码、显影、文件写入和哈希，未测多批并行负载或真机功耗。

## PERF-EXPORT-HDR · HDR 增益图线性化

8 位编码提交为 `20b01afb`。本项独立修改 `PhotonsExport/GainMapHEIC.swift` 的 GainMapPixels。对 Float16 的每种位模式预计算原 sRGB 曲线，运行时直接读取 Float，免去每像素三次重复计算。首次创建表后常驻 256 KiB，保留负值、非有限值处理及所有量化步骤，可独立回退。

同上 600 万像素样本，线性值取原数组 × 2，headroom 为 4，半尺寸增益图，计时仅含 GainMapPixels 初始化。ISO RGB 137.51 → 53.62 ms，ISO 单通道 105.62 → 34.18 ms，Apple 117.39 → 40.57 ms。每种新旧输出 SHA-256 一致。`swift test --filter 'GainMapInvalidPixelsTests|HDRGainMapTests|HDRFormatTests|HLGExactLookupTests'` 共 39 项，38 通过，1 失败。新增的 65,536 种输入逐位对照全部通过。Apple HEIC 重建测试 `testAppleGainMapCarriesHeadroomAndTMap` 为 39.19773279650591 dB，门槛 40 dB。用本轮优化前的 Release 二进制 `swift test -c release --skip-build --filter 'HDRGainMapTests/testAppleGainMapCarriesHeadroomAndTMap'` 复现完全相同的值，未修改画质或放宽断言。

## PERF-CACHE-KEY · 预览、直方图和渲染键

增益图提交为 `007f5c77`。本项独立修改 `PhotonsCore/Stage.swift` 的 KeyBuilder，直接输出小写十六进制，取代 32 次格式化。图库 `ThumbKey` 在初始化并归一化后仅生成一次摘要，`HistogramCache` 复用文件名，iPad `MobileEngine` 沿用原始字节生成相同路径。每个缩略图键多保存一份摘要字符串。原文件格式与版本未变，可独立回退。

本次 `swift build -c release --target PhotonsCatalog` 成功。优化编译前后各构造 1 万个 `preview("test-<序号>", .t2048)`，拼接 digest、relativePath 和直方图 recipe，预热 1 轮后 5 轮中位 851.88 → 32.38 ms，合并字节 SHA-256 相同。这里没有读图。新增 `ThumbnailCacheTests` 对照所有文件族、占位状态、UTF-8 和原 CryptoKit 格式。

`swift test --filter 'ThumbnailCacheTests|ThumbnailHDJPEGTests|HistogramCacheTests|ThumbFingerprintScope405Tests|CacheVersionTests|PhotonsCoreTests.WindowTests|PhotonsCoreTests.MaskTests'` 共 116 项，112 通过、1 跳过（未启用 PHOTONS_BENCH 的三蒙版帧预算）、3 失败。`ThumbFingerprintScope405Tests` 中中性、裁切旋转及去雾的三个固定哈希与现版本不符。以本次改动前的 Release 测试包 `swift test -c release --skip-build --filter ThumbFingerprintScope405Tests` 重跑，三条实际值及预期值逐字相同，未重写历史固定值。iPad 模拟器另跑 `testPairedPreviewCacheSurvivesToggleRestartAndInvalidatesEdits`、`testClearCacheKeepsLibraryOriginalsEditsFoldersAndProfiles`、`testLegacyPreviewIsRegeneratedAfterEngineUpgrade`、`testRAWControlDefaultsAndCapabilitiesSurvivePreviewCache`，4 项全通过。

## PERF-CACHE-DECODE · 复用相同尺寸的缩略图解码

缓存键提交为 `49eea482`。本项独立修改 Mac `ThumbnailProvider.deliver`。同一任务的订阅者本已共享磁盘读取，但仍分别解码。现在在解码前按完整键和确切显示尺寸再次查询内存，复用同一位图，回主线程仍校验缓存代次。只在有数据时复用，取消和失败不变。可独立回退。

新 `ThumbnailPQJPEGTests/testJoinedCellsShareOneDecodePerDisplaySize` 先在旧代码上确认 68、180、68 三个请求解码 3 次，改后同一张磁盘 PQ JPEG 读取 1 次、解码 2 次、交付 3 次，两个 68 像素请求得到相同对象。`swift test --filter 'ThumbnailPQJPEGTests/testJoinedCells|ThumbnailPQJPEGTests/testDecodeDownsamples|ThumbnailRefreshTests|PreviewCacheManagementTests|GridHistogramCacheTests|ThumbnailDisplaySize223Tests|ThumbnailServiceTests'` 42 项全通过。内存被淘汰或完全独立且同时开始的任务仍可能重解码。

## PERF-CACHE-IPAD · 预览目录管理

Mac 解码提交为 `651fa5a8`。本项独立修改 `MobileEngine` 和新增 `MobilePreviewDiskCache`。旧实现每写一个预览都遍历目录、获取属性、排序。现在引擎串行维护大小与读写时间，覆盖先扣旧值，超过 512 MiB 才从内存记录中选取最旧文件淘汰。首次写入、目录时间戳改变、清理或 I/O 失败后重新建立记录。无磁盘索引或迁移，可独立回退。同一引擎外绕过原子替换直接修改文件内容可能要到下次重建才反映，假定图库由当前引擎管理。

本次模拟器运行 PERF-CACHE-KEY 的 4 项及新增 `testDiskPreviewBudgetTracksOverwriteRecencyRestartAndExternalChanges`，5 项全通过。macOS 上 `swiftc -O` 使用旧循环和新实现，空目录连续原子写入 100 个 4 KiB 文件，扫描次数 100 → 1，预热后 5 轮中位 29.93 → 17.76 ms。只测本机文件操作，不代表实体 iPad 的读图速度。

## PERF-IMPORT-IPAD · 大批量入库后的照片列表

预览目录提交为 `ddd77abc`。iPad `MobileEngine.photos` 原先沿用默认 200 行查询上限，且每张照片都单独查询源根。现在读取所有可见记录，对复制管理的文件一次读根并拼接库内路径，引用文件仍通过原授权逻辑。排序及堆叠过滤不变，无迁移，独立可回退。

`IPadEngineTests.testLibraryShowsEveryManagedPhotoBeyondFirstTwoHundred` 实际导入 205 个 PNG，移除临时来源，重新打开测试库。旧实现只显示 200，修改后 205 个 ID 全部匹配，原片可读、自然排序正确。模拟器同时跑 DROP-IPAD 的 3 项，共 4 项通过。查询源根从每张一次降至正常复制图库每次刷新一次，未测十万张的内存，完整列表仍按总数占用内存。

## PERF-IMPORT-FOLDER · iPad 文件夹归档

图库列表修复为 `a69512dc`。本项使用原有 `ImportSummary.addedAssetIDs`，无需依赖该列表修复。`MobileEngine` 到 `MobileLibraryFolders` 的导入归档原先比较导入前后的整库列表，随后手动移动逻辑又读取一次整库。现在直接写入本批新增 ID，空批次不写，仍检查目标文件夹，保留手动移动的有效性检查。可独立回退。

本次模拟器 `testFolderImportAssignsOnlyNewIDsAndLeavesDuplicatesInPlace`、205 张列表回归和 DROP-IPAD 三项共 5 项通过。验证混合批次、允许独立副本和纯重复批次均不会改动旧照片分组。归档阶段的整库枚举排序从 3 次降至 0，完成后的正常界面刷新仍在。文件夹索引仍整份原子写入，未测大索引下的写入延迟。

## DROP-IPAD-RAW · 拖放原片后缀

依赖 DROP-IPAD `551c6ead`。复核发现 DNG、CR3、NEF 等均属 RAW，只比较大类会把来源应用建议的 CR3 后缀套到实际提供的 DNG。`MobilePhotoDrop` 现在只从建议名取文件主名，扩展名使用交付文件的支持后缀或其类型声明。先回退本项再回退 DROP-IPAD。

模拟器用 `testDroppedDNGKeepsDeliveredExtensionDespiteCameraSuggestedName` 检查建议名为 camera.CR3 的 converted.dng 暂存为 camera.dng，字节相同。此测试只模拟命名和传输。另跑既有同名 TIFF 拖放和 `testDNGCatalogUsesFullSizeAndRepairsLegacyPreviewDimensions`，共 3 项通过。未测试实际相机应用跨应用拖放。
