# 外置原片离线浏览与重连

基线为 `cd5e64b5`。用户指定由 Finder 负责断开，Photons 只识别状态、展示已有缓存并响应用户点击重连。图库和预览缓存需存放在仍可访问的位置。全程使用临时目录、图库和通知模拟断连，保留真实外置盘挂载。没有代码移植、PR 或 issue。用户随后指定交付 macOS 0.4.5（1）本地版与 TestFlight，均免订阅导出，分发到 Developer Beta 和 Private Beta。不推送 Git、不正式上架。

| 编号 | 独立验收内容 | 依赖 |
| --- | --- | --- |
| DRV-01 | 区分整盘离线和单文件丢失，校验原卷并恢复授权 | 基线 |
| DRV-02 | 无原片时通过缓存浏览缩略图与单图，重连后能恢复渲染 | DRV-01 |
| DRV-03 | macOS 磁盘状态监听、文件夹旁的断开提示与点击重连 | DRV-01、DRV-02 |
| DRV-03b | 配置 macOS 0.4.5（1）构建号与显式免订阅导出 | DRV-03 |
| DRV-04 | 构建、验证、备份及替换 Mac 本地版 | DRV-03b |
| DRV-05 | 签名、验证、上传 TestFlight | DRV-04 |
| DRV-06 | 核实 Apple 处理状态并分发至两个测试组 | DRV-05 |

各记录提交可用 `git log --oneline --grep='^DRV-'` 定位。如需回退，请逆依赖顺序处理。

## DRV-01　引用根的离线状态与卷身份

依赖基线 `cd5e64b5`。PhotonsCatalog 中的 SourceConnection、SourceAccess、CatalogAPI、Database、Availability 和 ImportService 共同处理状态与访问授权，附中英错误提示。按旧挂载点的路径边界标记离线，托管副本继续读图库。离线后禁止提供原片路径，释放目录和单文件授权，保留书签、照片和缓存。避免导入同名副本时移动离线记录。重连时重解书签并比对卷 UUID，支持只授权单文件的根。没有 UUID 的旧库沿用书签或路径。未改变数据库结构。

- 本次执行 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'SourceAccessTests|MissingFilesTests|LightroomMigrationTests|CatalogTests/test(Offline|FilenameChange|MovedFile)|IndependentImportTests|ImportUITests'`。界面 20、图库 30 项通过。未提供可选的本机 Lightroom 样本，跳过 1 项。新增测试首次依赖同秒建根时的排序，改按照片数量定位后复测通过。覆盖同名错误卷、书签跟随目录改名、无目录书签、重复导入、相邻目录、托管副本与断开后重试。未操作真实外置盘。回退需先撤 DRV-03、DRV-02。

## DRV-02　离线浏览缓存

依赖 DRV-01（`f5842c24`）。ThumbnailCache、ThumbnailService 和 ThumbnailProvider 将离线请求限制为只读缓存。先尝试当前编辑，再尝试具有相同内容标记的上次高清预览以及较小缓存。回退结果不写入当前编辑键，旧纵览可能早于最后一次调整。没有所有者标记的其他版本高清图不可用于回退。CatalogSession、网格、列表、胶片条和直方图跟踪连接状态，LoupeController 支持离线缩放、无缓存提示与同一锚点重连。InspectorView 暂停调整并提示，BackgroundTasks 和 PreviewPreparation 按每项实际派发时的可用性处理。保留图库编辑和评分记录。

- 本次执行 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'MissingFilesUITests|PreviewCacheManagementTests|PreviewCacheStorageTests|ThumbnailPQJPEGTests|BrowserListThumbnailTests|PlaceholderZoomTests|ThumbnailServiceTests|GridHistogramTests|PreviewFlicker363Tests|ThumbnailRefreshTests|OfflineLoupeTests'`。界面 37、图库 34 项通过，另有 6 项实拍或性能专项跳过。首次隔离在线与离线请求后，暂停的高清任务重复读同一缓存。已修复并复跑原共享解码测试，新增同键无缓存时不受暂停任务阻塞、旧版高清所有权与不污染新键、单图无缓存防串图、离线队列和保持选择等测试。未实际拔盘或跑全量测试。回退先撤 DRV-03。

## DRV-03　Finder 事件与文件夹旁重连

依赖 DRV-01（`f5842c24`）和 DRV-02（`0a2f0958`）。SourceVolumeMonitor 在后台按序处理卸载、挂载、唤醒和前台激活。CatalogSession 只发布当前图库的状态。BrowserPaneController 在离线引用根的名称旁显示橙色图标和“断开连接”，点击只重连该根，失败说明原因，保留选择。Finder 决定弹出，挂回时仍由用户点击。重新打开或手动重新扫描图库也会检查可用性。

- 本次执行 `PHOTONS_DRIVE_SNAPSHOT="$PWD/local/drive-offline-1219" PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'SourceVolumeMonitorTests|FolderTreeTests|BrowserPaneChrome423Tests|FolderRemovalTests|BrowserPaneDoubleClickTests|MissingFilesUITests|SourceAccessTests|PlaceholderZoomTests/testOffline'`。首次补全测试中的异步写入等待，检查截图发现最窄侧栏将 M10P 显示成省略号，改为先收起重复的文件夹图标。最终 58 个界面测试和 6 个图库测试通过，截图 `local/drive-offline-1219/offline-root.png` 保留名称、文字、符号和 36 张的计数。测试包含通知顺序、唤醒补查、失败保留记录、同一锚点、仅点击目标文件夹、重连后不抢选择。未实际弹出硬盘或跑全量、iPad 测试。回退移除提示和监控，不恢复已分发的软件。

## DRV-03b　指定构建免订阅导出

依赖 DRV-03（`955458df`）。按用户确认同时更新 Mac 版本与构建号、打包端和 PhotonsSubscriptions 的版本白名单、两端测试及 docs/testflight.md。条件为显式 `PhotonsOpenTestFlight=0.4.5-1` 且包版本与构建号一致。未携带标记的常规构建、未来构建和 iPad 策略不变。

- 本次 `plutil -lint scripts/App-Info.plist` 通过，`python3 -B -m unittest discover -s scripts/tests -p test_testflight.py` 12 项通过，`PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'PhotonsSubscriptionTests|SocialMediaSliceWindowTests|PanoramaBackgroundExportTests|ExportSheetLayoutTests'` 16 项通过。未测试真实支付和 iPad。回退只作用于重新构建的版本。

## DRV-04　本地安装与回归

依赖 DRV-03b（`0e08ed37`）。在干净工作区对 Vendor/ansel-denoise-swift、Vendor/hdrmerge-swift 和主包执行 `swift build -c release --disable-automatic-resolution`。以 `scripts/bundle-app.sh release` 和本地 `local/testflight-045-1/check-local.py` 显式写入 `0.4.5-1` 并重签。主程序 UUID 为 `D0447A42-F115-3046-9CBD-0B7CDF10EFE0`。包内 FilmData、Kernels、简体中文和英文资源与源目录比对一致，四个辅助程序签名和 11 份镜头配置摘要均通过。编译有未收录 PhotonsExtensions/README.md 和既有 Swift 警告。

- 本次回归命令为 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'FilmInspectorTests|BlackLevelCardTests/testTheCardSits|InspectorWorkspaceTests|CurvePanelTests/test.*(Order|Workspace|Group|Card)|CopySheetCardTests|BeforeAfterTests|BeforeAfterUITests|LoupeCompareSessionTests|CompareOriginalKeepsGeometry546Tests|FilmComparisonTests|TopBarChrome423Tests|TopBarStatusClusterTests|WhiteBalancePreviewTests|DecoderPolicy555Tests|DecoderModelCardTests|FilmMTFTests|FilmRenderTests|FilmSettingsTests|StageChainShapeTests|ThumbFingerprintScope405Tests/test(EveryStage|TheBaseline)|CopySettingsSectionsTests|FieldCoverageTests|HistoryTests/test.*[Ss]tage|CopySheetLightroomTests|PresetSnapshotTests|PresetTests|CopyPasteSettingsTests|CacheVersionTests|ThumbFingerprintScope405Tests/testFilmExposure|SourceAccessTests|MissingFilesTests|LightroomMigrationTests|CatalogTests/test(Offline|FilenameChange|MovedFile)|IndependentImportTests|ImportUITests|MissingFilesUITests|PreviewCacheManagementTests|PreviewCacheStorageTests|ThumbnailPQJPEGTests|BrowserListThumbnailTests|PlaceholderZoomTests|ThumbnailServiceTests|GridHistogramTests|PreviewFlicker363Tests|ThumbnailRefreshTests|OfflineLoupeTests|SourceVolumeMonitorTests|FolderTreeTests|BrowserPaneChrome423Tests|FolderRemovalTests|BrowserPaneDoubleClickTests|PlaceholderZoomTests/testOffline|PhotonsSubscriptionTests|SocialMediaSliceWindowTests|PanoramaBackgroundExportTests|ExportSheetLayoutTests'`。共选中 427 项，界面 237、导出 19、核心 89 和图库 75 项通过，共 420 项。另 6 项预览实片或性能专项和 1 项本机 Lightroom 图库测试跳过。未运行全量、iPad 或真实卸载硬盘测试。
- 用 NSRunningApplication 正常退出旧版。安装并启动 `/Users/leohe/Applications/Photons Studio 0.4.5 (1) Local.app`，检查 `com.nousresearch.photons`、版本与构建号、修订号 `0e08ed3`、免订阅标记、`codesign --verify --deep --strict`、`shasum -a 256 -c` 和可见主窗口均通过。未改系统应用目录中的版本。
- 保留旧版 `local/testflight-045-1/backup/Photons Studio 0.4.4 (2) Local-8217904.app.backup`。旧版签名有效，主程序摘要与替换前一致。需要回退时正常退出，另存新版，把完整备份放回 `/Users/leohe/Applications/Photons Studio 0.4.4 (2) Local.app`。回退文档不会恢复本机软件。

## DRV-05　Mac TestFlight 归档和上传

依赖 DRV-04（`a1a3aee0`）。此修订相较本地包的 `0e08ed37` 只有交付记录变化。沿用同一份 Release 主程序，在新目录中以 `PHOTONS_OPEN_TESTFLIGHT=0.4.5-1 python3 -B local/testflight-045-1/archive-mac.py` 调用 scripts/testflight.py，生成沙盒测试包、分发签名的 pkg 和 `.build/testflight-045-1/Photons-Studio-Mac-0.4.5-1.xcarchive`。产物与日志仅保留在本机。

- 本次 `python3 -B local/testflight-045-1/verify.py macos local/testflight-045-1` 通过。确认 `com.leoaokma.photons`、0.4.5（1）、免订阅标记、Apple Distribution 签名、描述文件、沙盒与全景子进程，11 份镜头配置摘要一致，未混入测试包、StoreKit 测试文件和所查 RAW 文件。归档与本地版主程序 UUID 相同，胶片表、渲染内核和本地化与源码一致。主程序和四个辅助程序各自匹配 dSYM。预编译 dnglab 缺源码级调试信息，`dwarfdump --debug-info` 未见编译单元，排查该组件崩溃时可用信息有限。
- 执行 `xcodebuild -exportArchive -archivePath .build/testflight-045-1/Photons-Studio-Mac-0.4.5-1.xcarchive -exportPath .build/testflight-045-1/export -exportOptionsPlist local/testflight-035-26/macos-upload.plist`。使用已有 macOS 手动签名配置，保留 0.4.5（1），包含符号。纽约时间 2026-12-19 01:36:02 收到 `Upload succeeded` 和 `EXPORT SUCCEEDED`，Apple 已接收并开始处理，日志为 `local/testflight-045-1/upload.log`。分组见 DRV-06。未上传 iPad 包、未提交正式上架。回退记录不会撤销远端上传或使构建号恢复可用。

## DRV-06　测试组与外测审核

依赖 DRV-05（`92021813`）。纽约时间 2026-12-19 约 01:40 通过内置浏览器核验 [macOS 0.4.5（1）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/eccef30d-2ec4-400f-92c0-f00d8667f146)。上传状态从 Processing 变为 Complete，构建从 Ready to Submit 进入分发。将中英文说明写在同一 What to Test 字段，包括免订阅导出、胶片与画幅、全局 A/B 和在 Finder 中弹出原片盘后的缓存浏览、重连。选择两个现有组，保留自动通知，提交 TestFlight Beta App Review。重新打开构建详情，说明回读一致，Groups (2)、Individual Testers (0)。

| 测试组 | 人数 | 该 Mac 构建的实际状态 |
| --- | ---: | --- |
| [Developer Beta](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/80db453c-65e8-44c3-a63e-7a1e5f461aa9/builds) | 5 | Testing，可测试 |
| [Private Beta](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/f5df1ef4-8e90-459a-9fb3-8b23a2f39624/builds) | 2 | Waiting for Review，等待 Apple 外测审核 |

两个组的 Builds 列表均已核实平台、版本、构建号和详情链接。未变更成员、旧包或正式发布状态。外测审核结果、个人安装及通知到达尚未验证。此步仅改交付记录，没有重跑代码测试。回退文档不会撤销远端分发。

## 本轮提交索引

| 编号 | Git 提交 |
| --- | --- |
| DRV-01 | `f5842c24` |
| DRV-02 | `0a2f0958` |
| DRV-03 | `955458df` |
| DRV-03b | `0e08ed37` |
| DRV-04 | `a1a3aee0` |
| DRV-05 | `92021813` |
| DRV-06 | 本节所在提交，可执行 `git log -1 --oneline --grep='^DRV-06 '` 查询 |
