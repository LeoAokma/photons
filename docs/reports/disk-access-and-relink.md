# Mac 外置原片访问与文件夹重新链接

以 `f3e2fef5` 为基线。只更新本机 Mac Local 版，保留系统应用目录中的安装包和 iPad 版本。无外部代码移植、PR 或 issue。提交可用 `git log --oneline --grep='^PH-0'` 定位，回退按依赖的逆序进行。

| 编号 | 可独立验收的改动 | 依赖 | 提交 |
| --- | --- | --- | --- |
| PH-01 | 关闭图库或退出时安全释放磁盘访问 | 基线 | `2a83ccc3` |
| PH-02 | 离线引用根可右键重新链接到新位置 | 原有离线功能，复用 PH-01 的关闭检查 | `2d5b52bc` |
| PH-03 | 本地 Mac 版本从 0.4.5（4）加到（5） | PH-01、PH-02 | `2baac8f3` |
| PH-03-local | 核验安装包、备份旧版、替换并启动 | PH-03 | 本节所在提交 `PH-03-local` |

## PH-01　关闭时释放磁盘访问

现场检查时 Photons 及其助手均未运行。`lsof -nP +f -- /Volumes/LeoSSD4T` 显示 FinderKit 的 AirDrop 扩展映射 3 个图片文件。这说明其他进程也在访问磁盘，无法确认系统拒绝推出的唯一原因。未干预该进程，未对用户硬盘执行卸载、强退或写入测试。

- “设置 → 工作区 → 启动与退出”新增默认开启的选项。AppDelegate 和 EditorWindowController 对正常退出及图库窗口关闭做检查。遇到导入、导出、图库迁移、HDR 合成、降噪和全景输出等活动任务会提示稍后重试。单独关闭图库前，请先关闭使用原片的工具窗口。关闭选项可沿用原有生命周期。
- CatalogSession 提交进行中的调整，刷新筛选条件，停止导入预览、版本预览升级、缩略图与画布请求。关闭窗口释放当前会话，应用退出还会停止旧图库后台预览。InspectorView 通过会话读取照片资料，移除 MarqueeText 中另开的数据库连接。PhotonsCatalog 先串行关闭 SQLite，再放开图库、原片目录和单文件的访问权，防止晚到的请求重新持有授权。书签、连接状态和原片均保留。
- 该选项不会主动推出或强制卸载磁盘。不可中断的解码可能短暂完成收尾。下次启动若勾选“重新打开上次使用的照片库”，仍会按原设置访问原片。构建号变化时，预览可能在后台重建。
- 本轮 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'SourceAccessTests|LibraryPreviewUpgradeTests|ApplicationPreferencesTests|SourceVolumeMonitorTests|FileAccessTests|MissingFilesTests|PanoramaBackgroundExportTests|InspectorMetadataTests'` 通过 52 项（界面 29、文件访问 5、图库 18），无跳过。`git diff --check` 通过。未运行全量或 iPad 测试。
- 另用 `hdiutil create/attach` 建 96 MiB HFS+ 测试卷，以 `photonsctl library create/import` 将临时图库和引用的 DNG 放在测试卷。首次隔离测试包漏拷贝本地化资源，系统报告 PID 66259 在 L10n.load 初始化时退出。补齐 SwiftPM 资源后，以独立包标识运行 `--library … --thumb-probe --seconds 4`，检测到两组 SQLite 主文件与 WAL 句柄。改为共享会话连接后复测只剩一组。两次均显示 1/1 照片、正常退出并通过 `hdiutil detach` 非强制卸载。测试日志在 `local/ph-disk-045-5/`。未实测其他程序仍占用时推出物理磁盘。

## PH-02　离线目录重新链接

原有“重新连接”会根据原书签和卷身份找回目录，不提供选择新路径的入口。BrowserPaneController 在已断开的引用根右键菜单提供“重新链接…”，传入点击的目录 ID。新路径可以在另一块盘。原来的重连按钮和卷校验不变。复用 PH-01（`2a83ccc3`）的访问管理和关闭检查。

- PhotonsCatalog/SourceRelink 按相对路径核对原片，包括折叠堆栈、独立导入和虚拟副本。每个相对路径只读取一次。Hashing 按块检查取消并处理读取错误。已占用的新目录、越界符号链接、全部缺失或同名内容不同均拒绝。部分缺失、Lightroom 迁移时没有可核对内容的原片须先确认，默认取消。大目录全量比对 SHA-256 需要时间，后台显示进度。
- 提交前重新核对目录身份和图库快照。在一个事务里更新原根的名称、位置、卷 UUID、书签、连接状态和对应缺失标记。沿用原照片 ID、显影、历史、相册和评分，原片不移动、不重导。CatalogSession 刷新当前选择，不重连其他盘。保留目录内部结构是必要条件，单个改名文件沿用原有查找功能。取消或校验失败时仍可重新连接旧目录。
- 本轮使用 `PHOTONS_TEST_RELINK_VOLUME` 指向新挂载的临时 HFS+ 卷，执行 `PHOTONS_TEST_RAW="$PWD/Tests/Fixtures/small-rggb.dng" PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter 'SourceRootRelinkTests|SourceAccessTests|SourceVolumeMonitorTests|FolderTreeTests|FolderRemovalTests|MissingFilesTests|MissingFilesUITests|LightroomMigrationTests|IndependentImportTests|ImportUITests|FileHasherTests'`，界面 63、图库 36 项通过，缺可选 Lightroom 样本跳过 1 项。SourceRootRelinkTests 验证不同卷、重新打开、取消、拒绝错片和等待确认时的变更。FolderTreeTests 与 SourceVolumeMonitorTests 覆盖菜单、进度界面、拒绝部分匹配、保持照片选择及其他离线根状态。临时卷正常卸载。`git diff --cached --check` 通过。未操作真实照片目录，未测试实体拔盘、全量或 iPad。回退代码不会还原用户已确认的新路径。

## PH-03　Mac Local 0.4.5（5）

依赖 PH-01（`2a83ccc3`）与 PH-02（`2d5b52bc`）。`scripts/App-Info.plist` 的 Mac 构建号从 4 加到 5，小版本仍为 0.4.5。本机原（4）Local 包有显式测试导出标记。PhotonsSubscriptions 仅在 macOS 的 `com.nousresearch.photons` 包内允许显式匹配新版本的本地测试配置。未标记构建、商店标识及 iPad 不变。未修改上传流程或上传。

- 本次 `plutil -lint scripts/App-Info.plist` 通过。以 PH-01 的小型 DNG 与中文环境执行 `swift test --disable-automatic-resolution --filter 'PhotonsSubscriptionTests|ApplicationPreferencesTests|SourceRootRelinkTests|SourceVolumeMonitorTests|SourceAccessTests|LibraryPreviewUpgradeTests|BackgroundTaskCancellationTests|NativeTrafficLightsTests|FolderTreeTests|InspectorMetadataTests|RecentLibraryUITests'`，界面 78、图库 15 项通过，无跳过。包括新旧标记、错误版本、商店包边界、预览、窗口、离线、重连和重新链接的回归。未测实际支付、全量或 iPad。回退需另行恢复旧版应用，安装结果在 PH-03-local 记录。

## PH-03-local　安装、退出检查及重新启动

依赖 PH-03（`2baac8f3`），包含 PH-01 和 PH-02。2026-12-21 本机操作。交付记录只修改本文，不改变安装包中的代码修订号。未上传 TestFlight，未推送 Git。

- 对主工程、`Vendor/hdrmerge-swift` 和 `Vendor/ansel-denoise-swift` 执行 `swift build -c release --disable-automatic-resolution`，均成功。有既有 Swift 并发等编译警告。用独立的 `PHOTONS_APP` 路径执行 `scripts/bundle-app.sh release`，保留旧 Local 的导出设置，写入匹配 0.4.5-5 的本地测试标记，再用 `codesign --force --sign - --timestamp=none` 签名。新旧 Info.plist 仅构建号、代码修订和该标记变化。
- `codesign --verify --deep --strict`、四个辅助程序签名、HDR 合并与降噪程序的 `shasum -a 256 -c`、`scripts/package-film-data.sh verify` 的 14 套颜色表和 11 套 MTF 表全部通过。中英文 JSON 与源码按字节相同，17 条新文案占位符核对通过。用 `dwarfdump --uuid` 确认打包与编译的主程序 UUID 均为 `58A653D3-93E5-35DC-B0F5-FDADC795AF93`。
- 安装前 NSRunningApplication 未发现运行的旧版。旧版 0.4.5（4）Local、代码 `5643c0e` 完整移到 `local/ph-disk-045-5/previous/Photons Studio 0.4.5 (4) Local.app`。新版安装到 `/Users/leohe/Applications/Photons Studio 0.4.5 (5) Local.app`。移动前后两个包的签名和主程序摘要均核对通过。未改动系统应用目录下的 TestFlight 包和更早的本地（1）版。
- 通过 `open` 启动已安装的（5），NSRunningApplication 和 CGWindowList 确认主窗口可见。对 LeoSSD4T 只读检查，`lsof -nP +f -- /Volumes/LeoSSD4T` 显示 Photons（PID 69898）5 条映射，AirDrop 3 条。请求 NSRunningApplication 正常退出并等待进程结束，复查 Photons 和辅助进程均不再运行，盘上只剩 AirDrop 3 条映射。未尝试推出这块物理盘。重新打开（5）后只有一个主进程（PID 69952），启动完成且主窗口可见，未发现新版崩溃报告。打开图库可能再次产生访问。首次隔离测试崩溃见 PH-01。
- 验证脚本和日志位于 `local/ph-disk-045-5/`，其中 `quit-reopen.log` 是正常退出前后的对照。未重跑全量、iPad、真实付款或物理卸载。回退时正常退出新版、另存（5）包，将备份的（4）移回 `~/Applications` 并启动。回退文档提交不会自动更换应用。可用 `git log -1 --format=%h --grep='^PH-03-local '` 取得本节提交号。
