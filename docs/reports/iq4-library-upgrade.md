# IQ4 竖幅接片预览与版本升级

2026-12-19，基于 Mac 0.4.5（1）`f25f3ad2`。编号为提交标题前缀，可用 `git log --oneline -- docs/reports/iq4-library-upgrade.md` 定位。用户希望先核对老图库，明确问题出现在接片合成预览，同时要求每次版本更新时重新生成预览。各项没有外部代码移植、PR 或 issue。

| 编号及提交 | 验收点 | 依赖 |
| --- | --- | --- |
| IQ4-LIB-01 `8a9b981a` | 用旧库、真实原片、旧 Bayer 缓存及受控元数据冲突对照 | f25f3ad2 |
| IQ4-PANO `0cf87952` | 接片按原始像素和拍摄方向确定画幅，防止拉伸 | IQ4-LIB-01 |
| IQ4-LIB-02a `5099dd0e` | 按 Mac 版本与构建号区分预览和直方图，保留离线占位 | IQ4-PANO |
| IQ4-LIB-02b `e6eec572` | 每个 Mac 版本和构建首次开库时后台更新全库预览 | IQ4-LIB-02a |
| IQ4-LIB-03 `291299ae` | 回归切库、重开、原片重连与接片预览 | IQ4-PANO、IQ4-LIB-02b |

## IQ4-LIB-01 旧库升级与故障边界

使用本机 `local/iq4-upgrade-045/` 中隔离的 SwiftPM XCTest 探针。分别提取 0.4.4（1）`23f14353`、0.4.4（2）`9b893e2b`、0.4.5（1）`f25f3ad2` 的 Sources，用相同固定版本的 GRDB、项目依赖和内置 dnglab。通过 `swift test --package-path … --filter UpgradeProbe` 驱动真实 CatalogSession、ThumbnailProvider、RAWDecoder 和 PanoramaEngine。测试使用引用导入，不改原片或用户图库。历史版本用对应源码运行，未从 TestFlight 安装。保留本机脚本和日志，不提交照片或生成的图库。

- 素材为“澹宁堂接片导JPG测试”下 P0001633–P0001637。图库 A 由 build 1 建立，使用同一个包路径升级。单张和图库测试中，build 1 全部记录方向 8，但产生 512 × 384 预览、14204 × 10652 的横向显影。build 2 首次显示时全部换键，生成 384 × 512 预览，方向 8，显影 10652 × 14204。切至空库 B 再切回 A，结果正确。
- 0.4.5（1）打开该库时命中正确的竖幅缩略图。切库、清预览缓存、从测试库移除并重新引用导入 P0001633 后均正常。测试中的离线单图占位也为 384 × 512。此次发布间显影算法指纹已变，旧 HD 家族按原有布局规则清理。日志为 `1.log` 至 `3.log`。
- 接片窗口通过 `EditorWindowController.panoramaAction` 将原片 URL 传给 `PanoramaEngine.analyze`。普通移轴预览经 `LCCProfileBuilder.linearImage` 重新显影，使用完整像素和拍摄方向。已有图库的缩略图、原片转出的 Bayer DNG、窗口中的合成预览是三个不同的数据来源。单独删缩略图无法保证接片方向修复。

### 接片窗口的合成预览

再次用 build 1 单独创建含五张原片的测试库。对三个版本逐一从该库取原片 URL，显式恢复 build 1 生成的 Bayer 缓存到每个隔离测试进程，再调用接片窗口相同的 `PanoramaEngine.analyze`，无手动移轴提示。保存 `plan.preview`，见本机 `portrait/` 及 `pano-*.log`。每次读取五张的方向均为 8，单帧目标 10652 × 14204，后背 40 × 53.4 mm。

| 版本 | 合成预览 | 画布 | 表现 |
| --- | --- | --- | --- |
| 0.4.4（1） | 687 × 1800 | 10678 × 27993 | 显影侧转，错误纵向排列 |
| 0.4.4（2） | 1800 × 1221 | 20996 × 14239 | 竖幅单帧，水平排列 |
| 0.4.5（1） | 1800 × 1221 | 20996 × 14239 | 竖幅单帧，水平排列 |

上述测试不能复现纯粹因沿用旧库导致的升级后拉伸。为检验对宽高语义的依赖，另在隔离副本中只交换 EXIF 0xa002 与 0xa003 的两个 SHORT 值，模拟外部元数据已按显示方向记录尺寸。传感器有效尺寸仍为 14204 × 10652，方向仍为 8，像素未动。0.4.5（1）的接片对副本再次交换宽高，得到错误的 14204 × 10652 横向目标，两个方向独立缩放使单帧变形，合成画布 27996 × 10678。用副本设置 PHOTONS_TEST_IIQ_STITCH，运行 `swift test -c release --filter IQ4LCCTests.testFivePortraitFramesRegisterAcrossTheHorizontalAxis` 报告 6 处断言失败。另存 `swap-preview-before.preview.jpg`。这是受控条件下的复现，不能据此判定内测用户的文件或操作。该项仅记录结果，回退不改变程序。

## IQ4-PANO 让接片预览按 IIQ 传感器顺序确定画幅

依赖 IQ4-LIB-01 `8a9b981a`。在 PhotonsCore 新增 `IIQGeometry`，只读取 IIQ 文件头和有上限的飞思目录。0x10c、0x10d 为有效像素尺寸，参考项目内 dnglab/rawler 的 iiq.rs。0x100 的低两位结合实拍样片和 [ExifTool 的方向说明](https://github.com/exiftool/exiftool/blob/master/lib/Image/ExifTool/PhaseOne.pm#L32-L40) 核对。保留 ImageIO 显式旋转和镜像，缺失或默认方向用相机记录，无法解析的布局保留原兼容路径。

图库新导入、预览、转换缓存和接片使用同一套方向规则。PhotonsPanorama 的 PanoramaSource 只对有效像素旋转一次，原生解码的宽高和方向异常时走 Bayer 转换。LCCProfileBuilder 在接片输入缩放前校验像素比例，允许预览解码有两个像素的取整差异，超出时用中英文消息提示具体原片，避免继续输出变形画面。未修改原片、已有图库记录、拍摄标注或用户选择的校准配置。

本次 `swift build --target PhotonsUI` 与 `swift build -c release --target PhotonsPanorama` 成功。IIQBayerTests 6 项以及 IQ4LCCTests 的比例检查通过。IQ4LibraryTests 首次因测试路径拼写为 photos 而系统返回 Photos 的 URL 比较失败，按实际路径用 xcrun xctest 重跑两项均通过。受控副本的单帧显影与灰片、五帧自动接片两项均通过，含真实合成预览比例断言。Release 探针合成预览由 1801 × 687 恢复为 1800 × 1221，画布由 27996 × 10678 恢复为 20996 × 14239。修复后副本预览与未改动原片在 0.4.5（1）生成的正确预览逐字节一致。实际导出渲染缩至 2048 × 1389。

本次原片为 IQ4 150MP，实际方向 1 和 8，其余旋转和异常标签用合成目录测试。未在用户的电脑、其他后背或 iPad 上测试。回退会重新允许冲突的 EXIF 尺寸拉伸预览。版本级缓存重建另行提交。

## IQ4-LIB-02a 按版本区分磁盘预览和直方图

依赖 IQ4-PANO `0cf87952`。以前只有显影算法指纹或特定格式的键发生改变才会更新缓存，普通版本变动可能复用旧预览。Mac 的 CatalogSession 现在读取应用版本和构建号，传给每库的 ThumbnailCache 和 HistogramCache。缩略图文件名携带构建摘要，直方图的有效性校验包含构建号。内存仍按图库会话隔离。兼容旧图仅在离线时供网格及单图临时显示，不写入当前键。IIQ 离线高清图不能按内容哈希随意回退到早于方向修复的文件。新文件发布后清理对应旧预览，移除照片时也清理旧版本。命令行与未指定应用版本的测试保持原有格式。

本轮 `swift test --filter 'ThumbnailCacheTests|CacheVersionTests|PreviewCacheStorageTests|HistogramCacheTests|ThumbnailRetentionTests|PreviewCacheManagementTests|ThumbnailServiceTests'` 通过 77 项。覆盖跨版本、同版重开、仅 build 改变、离线占位、移除及缓存清理。当前实现针对 Mac，iPad 的独立存储保持不变。缺少兼容离线预览时需重连原片。回退此项也需回退后续重建入口，旧程序可能重算自己的缓存。

## IQ4-LIB-02b 在每个图库首次打开时后台更新

依赖 IQ4-LIB-02a `5099dd0e`。CatalogSession 在打开图库时核对当前应用版本和构建号。通过 CatalogAPI 遍历全部未删除照片，包含堆叠成员和筛选隐藏的记录。BackgroundTasks、PreviewPreparation 复用原有浏览预览队列，每次按最新的编辑状态取一张，允许屏幕项优先。已有当前版本预览的项目跳过。缩略图与有编辑时的高清浏览图按需选择，其他缩放级别在使用时按新版本生成。无需改数据库结构、重新导入或改写原片。

每库的 ThumbnailCache 在完整成功后才原子写入完成标记。离线时暂留兼容预览并提示，重连、授权、重新定位或重开后可补做。手动取消、切库、清理过程中断及解码失败后保留未完成状态。两种语言均有任务提示。大库扫描只在内存中保留待检查的 ID，仍可能耗时并占用磁盘。未测真实拔盘、万张大库和 iPad。回退会停用自动任务，不影响已留存的原片和编辑。

本次 `swift build --target PhotonsUI` 成功。初版测试因用非 JPEG 字节模拟旧缓存，触发写入校验，换成有效 JPEG 后通过。本次 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'LibraryPreviewUpgradeTests|SourceVolumeMonitorTests|MissingFilesUITests|PreviewCacheManagementTests|PreviewCacheStorageTests|OfflineLoupeTests'` 27 项通过，无跳过。新增四项测试覆盖 build 变化、大版本号变化、同版重开、堆叠与相册、评分和调整保留、切库与取消、清理、离线后增量重试、无效照片修复后重试。

### 追加交付要求

| 编号 | 内容 | 依赖 |
| --- | --- | --- |
| TEXT-01 `9fd11833` | 中文胶片曝光基准名称 | 可独立验收 |
| TEXT-02 `9e49f508` | 文件夹断开状态中英文 | 可独立验收 |
| DIST-01a `58281ab5` | Mac 0.4.5（2）免订阅构建设置 | IQ4-LIB-03、TEXT-01、TEXT-02 |
| DIST-01b `59f21354` | Mac 归档、验证和上传 | DIST-01a |
| DIST-01c（本节提交） | 内置浏览器配置并检查两个测试组 | DIST-01b |

## TEXT-01 中文胶片面板

独立文案调整。PhotonsLocalization 的 zh-Hans.json 将“胶片曝光”统一为“胶片曝光基准”，同一键也用于重置、编辑历史。相应提示同步更新。“明暗”的曝光、英文胶片名称和处理算法保持原状。执行 `PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'FilmInspectorTests|FilmSettingsTests'` 共 16 项通过。核对 276 pt 面板快照，标签和 EV 数值完整。未检查其他字号，回退只影响名称。

## TEXT-02 离线文件夹状态

独立文案调整。PhotonsLocalization 的 source.disconnected 现为“已断开”和小写“disconnected”。保留点击重连的操作及无障碍说明。初次检查最窄英文侧栏只显示图标，BrowserPaneController 现优先保留状态文字，紧凑时收起硬盘图标。FolderTreeTests 增加标题、提示和最窄布局断言。用 PHOTONS_LANGUAGE=en 和 zh-Hans 分别运行 `swift test --disable-automatic-resolution --filter 'FolderTreeTests.testOfflineRootButtonReconnectsOnlyThatFolderWithoutSelectingIt|SourceVolumeMonitorTests'`，每种语言各 3 项通过。核对两张截图，名称、状态和计数分离。实际可用宽度更小时仍会退回图标。未拔盘。回退不影响卷连接逻辑。

## IQ4-LIB-03 旧图库与接片联合验证

依赖 IQ4-PANO `0cf87952`、IQ4-LIB-02b `e6eec572`。补做旧 Bayer 缓存的精确命中检查。最初隔离测试的目录大小写不统一，不能证明每个旧文件都被复用。用系统返回的 Photos 路径重新匹配，逐一断言每张实际打开的 DNG 文件名来自 build 1 的五份缓存，读取方向均为 8。0.4.4（2）及 0.4.5（1）均生成 1800 × 1221 合成预览和 20996 × 14239 画布。见 `confirmed-2.log`、`confirmed-3.log`。

用 e6eec572 的 Sources、隔离的 `swift test --package-path … --filter UpgradeProbe`，向测试会话注入版本 0.4.5-2。打开 0.4.4（1）的原测试图库，后台逐张生成五张 384 × 512 预览并记录完成。同版本重开无重建任务，再注入上述五份旧 Bayer 缓存，核对实际打开路径及方向，经 PanoramaEngine 重新计算，预览 1800 × 1221、画布 20996 × 14239。见 `final.log`、`final-probe.swift`。用 cmp 对照 `portrait/final.jpg`、`original.preview.jpg`、`swap-preview-after.preview.jpg`，三者逐字节一致。已清理隔离测试用的重复源代码、模拟原片副本及临时 DNG，保留脚本、日志和预览。

合入两项文案后，按 IQ4-LIB-01 的真实样片和小型 DNG 夹具运行 `swift test --disable-automatic-resolution --filter 'ThumbnailCacheTests|CacheVersionTests|PreviewCacheStorageTests|HistogramCacheTests|ThumbnailRetentionTests|PreviewCacheManagementTests|ThumbnailServiceTests|LibraryPreviewUpgradeTests|MissingFilesUITests|IQ4LibraryTests|IIQBayerTests|FolderTreeTests|SourceVolumeMonitorTests|FilmInspectorTests|FilmSettingsTests'` 共 146 项通过，零跳过。另执行 `git diff --check f25f3ad2 HEAD` 通过。未获取内测用户原库、出问题那组原片及机器环境，不能认定该用户的触发条件，也不能认定用户操作有误。未跑全量测试。此次仅记录验证，回退无运行时影响。

## DIST-01a Mac 测试构建号和导出权限

依赖 IQ4-LIB-03 `291299ae`、TEXT-01 `9fd11833` 和 TEXT-02 `9e49f508`。scripts/App-Info.plist 的 Mac 版本为 0.4.5（2）。scripts/testflight.py 和 PhotonsSubscriptions.swift 同时允许显式匹配的 0.4.5-2 测试标记。普通构建和错配版本继续使用订阅。不改变 iPad 配置。更新 docs/testflight.md 及两套测试。

本次 `plutil -lint scripts/App-Info.plist` 成功，`python3 -B -m unittest discover -s scripts/tests -p test_testflight.py` 12 项通过，`PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'PhotonsSubscriptionTests|SocialMediaSliceWindowTests|PanoramaBackgroundExportTests|ExportSheetLayoutTests'` 16 项通过，无跳过。未测试真实购买。回退将使新打包不再承认该版本的开放标记，已签包不受影响。

## DIST-01b Mac 0.4.5（2）归档与上传

依赖 DIST-01a `58281ab5`，本节提交可执行 `git log -1 --oneline --grep='^DIST-01b '` 查阅。未修改发布代码。主工程、Vendor/hdrmerge-swift、Vendor/ansel-denoise-swift 分别执行 `swift build --package-path … -c release --disable-automatic-resolution` 成功。沿用 DRV-05 的本机签名流程，适配 0.4.5（2），本次所有脚本和日志位于 `local/testflight-045-2/`。本地包由 scripts/bundle-app.sh release、check-local.py 签名并验证，保留在该目录，未替换已安装的 0.4.5（1）。

- `PHOTONS_OPEN_TESTFLIGHT=0.4.5-2 python3 -B local/testflight-045-2/archive-mac.py` 生成分发包、沙盒检查和归档。执行 `python3 -B local/testflight-045-2/verify.py macos local/testflight-045-2` 通过。核对 com.leoaokma.photons，Apple Distribution 签名、描述文件、沙盒接片进程、11 份镜头配置、四个辅助程序和主程序的 dSYM UUID 均通过。未混入测试包、所查原片及 StoreKit 测试文件。预编译 dnglab 无源码级符号，dwarfdump 显示其余四个程序有调试编译单元。
- 本地包和归档的主程序 UUID 均为 `BBE1282C-0474-303A-AB4C-357C9B42CD16`，修订 `58281ab`，免订阅标记 `0.4.5-2`，两份中英文资源均逐字节匹配当前源码。以上均为本次实际检查。未进行用户图库操作或 iPad 发布。
- `xcodebuild -exportArchive -archivePath .build/testflight-045-2/Photons-Studio-Mac-0.4.5-2.xcarchive -exportPath .build/testflight-045-2/export -exportOptionsPlist local/testflight-035-26/macos-upload.plist`。纽约时间 2026-12-19 12:26:09 收到 Upload succeeded 和 EXPORT SUCCEEDED，见 upload.log。上传时内置浏览器的 Apple 登录已过期。此步仅核实上传回执，TestFlight 处理和分组由 DIST-01c 跟踪。回退此记录不会撤销远端上传。

## DIST-01c 启用开发组并将外测审核切换至新构建

依赖 DIST-01b `59f21354`。用 `git log -1 --oneline --grep='^DIST-01c '` 可检索本节提交。网络上传使用 Xcode，后续全部在内置浏览器操作。登录恢复后确认 Photons Studio 的 [macOS 0.4.5（2）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/9c091d60-de17-491b-a44f-04aa3adaaa70) 处理状态从 Processing 变为 Complete。保存双语 What to Test，回读与输入相同。说明涵盖旧图库直接选取竖幅 IIQ 接片、自动重建、切库、断开重连、面板更名及免订阅导出。副本位于 `local/testflight-045-2/what-to-test.txt`。

最初构建页和外测组均禁用新构建的外测选项。[0.4.5（1）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/eccef30d-2ec4-400f-92c0-f00d8667f146) 当时为 In Review。按用户追加的直接替换外测包要求，在旧包执行 Remove from Review。旧包变为 Ready to Submit，新包外测项随即开放。选择 Private Beta，保留自动通知并提交新包审核。新包回读 Groups (2)，从 Private Beta 移除旧包时核对确认框中的组和版本，操作后网页显示移除成功。未执行对所有组生效的 Expire Build。相关规则参见 Apple 的[外测组管理](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/)与[停止构建测试](https://developer.apple.com/help/app-store-connect/test-a-beta-version/stop-testing-a-build/)。

纽约时间 2026-12-19 约 12:33 在两个组各自的 Builds 页核实 macOS 版本、构建号、链接及以下状态。

| 测试组 | 人数 | 0.4.5（2） | 0.4.5（1） |
| --- | ---: | --- | --- |
| [Developer Beta](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/80db453c-65e8-44c3-a63e-7a1e5f461aa9/builds) | 5 | Testing | Testing，保留回退 |
| [Private Beta](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/f5df1ef4-8e90-459a-9fb3-8b23a2f39624/builds) | 2 | Waiting for Review，等待 Apple 批准 | 已撤审并从该组移除 |

外测审核结论、通知送达和个人安装情况尚未验证。未调整成员、其他版本或正式发布状态。本次仅记录分发，未重跑代码测试。回退文档不会改变远端状态，旧包若再送审需重新安排。
