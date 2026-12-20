# IQ4 竖幅和照片库预览修复

本分支以个人仓库已公开的 6eb15a07 为起点。来源编号对应贡献者的开发分支，各项在此单独移植和验证。涉及原片的测试由环境变量 PHOTONS_TEST_IIQ、PHOTONS_TEST_IIQ_PORTRAIT、PHOTONS_TEST_IIQ_STITCH 和 PHOTONS_IIQ_HELPER 指向本机样片与解码工具。提交不包含样片、原始照片库或发行资料。

## PR-03a 保留竖幅 IIQ 的显影方向并识别错误的 Bayer 缓存

来源为个人分支 17853f1f，依赖 公开分支 6eb15a07。旧转换文件可能丢失方向，导致接片时用横图填充竖幅区域。IIQBayer 和 IIQImageCache 保留方向、检查旧缓存，并加入 IIQBayerTests 与 IQ4LCCTests 的显影、LCC 和接片回归。

本次 swift test --filter 'IIQBayerTests|IQ4LCCTests.testPortraitOrientationSurvivesDevelopmentAndPlateConversion' 通过 4 项，使用 IQ4 竖幅原片。

未在此步跑五帧注册或全套测试。后续 PR-03b 和 PR-03c 依赖此项，应先回退后续改动。

## PR-03b 避免重复旋转已转正的 IIQ 预览并隔离旧缩略图

来源为个人分支 657ac209，依赖 PR-03a 7f536236。PreviewImage 比对像素方向与原片。ThumbnailCache 为 IIQ 的预览与编辑缓存更新版本，App、CLI、UI 缩略图和 LCC 统一传入源格式。保留当前分支按需计算摘要的行为。

本次 swift test --filter 运行 IIQBayerTests、ThumbnailCacheTests 及 IQ4LibraryTests.testPortraitImportBrowseEditExportAndSwitchLibraries，27 项通过，含实拍竖幅导入、浏览、编辑、导出和切库。

未验证所有型号的嵌入 JPEG。回退时需先撤销后续缓存隔离与几何修复，旧缓存键可能再次命中。

## PR-03c 用 IIQ 有效像素与拍摄方向计算接片尺寸并阻止错误拉伸

来源为个人分支 0cf87952，依赖 PR-03a 7f536236 和 PR-03b fb478fc6。部分 IIQ 的标准尺寸已转正，旧流程再次交换宽高。IIQGeometry 仅读取受限的相机目录，MetadataReader、RAWDecoder、ImageSourceDecoder、IIQImageCache 和 PanoramaModel 共用方向与尺寸。LCCProfileBuilder 拦截超过舍入误差的比例冲突并给出双语提示。

本次 SwiftPM 调试构建完成。xcrun xctest 分别运行 testPhaseOneDirectoryUsesSensorOrderAndValidatesEntries 与 testIIQAspectRejectsStretchedRegistrationInputButAllowsPreviewRounding，2 项通过。实拍综合回归另行汇总。

未知 IIQ 布局继续由 ImageIO 处理。未验证全部机背，回退会撤去比例保护。

### PR-03 实拍回归

在 3fa861ff 对应实现上运行 `swift test --filter 'IIQBayerTests|IQ4LCCTests|IQ4LibraryTests'`，13 项通过，无跳过。五张竖拍输入均为 10652 × 14204、方向 8，横向注册为 20996 × 14239，恢复接片快照后渲染为 1200 × 814。覆盖横竖幅导入、浏览、编辑、导出、切库、LCC 及旧 Bayer 缓存，不代表验证了全部机背。

## PR-04a 按卷识别离线原片并在重连前核验来源

来源为个人分支 f5842c24，依赖 6eb15a07 的文件授权及 PR-03c 3fa861ff 所在分支。卷卸载时原片可能被误记为丢失。SourceConnection、SourceAccess、CatalogAPI 与 ImportService 记录和校验来源，Database 更新结构，Availability 只向在线根写入缺失状态，保留本分支已有文件级书签流程。

本次 swift build --target PhotonsCatalogTests 成功，xcrun xctest 运行 MissingFilesTests、SourceAccessTests、ImportRootSelectionTests 和 IndependentImportTests 共 22 项通过。

临时目录模拟，未实际卸载磁盘。旧库无卷标识时仍需依靠书签和原路径。回退时先撤销上层离线与重连逻辑，不要删除用户数据。

## PR-04b 离线时只显示当前照片已有的预览并在重连后重绘

来源为个人分支 0a2f0958，依赖 PR-04a d3224e36 和 PR-03b fb478fc6。原片断开后排队的解码会失败，切换照片还可能残留旧画面。更新 ThumbnailCache、ThumbnailService、ThumbnailProvider、PreviewPreparation、CatalogSession 及网格、胶片条和单图控制器，离线只读缓存，不改变选择与编辑。

本次初跑发现旧分支没有测试用的 catalogForTransfer，改用 captureAnnotationCatalog 取得当前库。swift test --filter 'ThumbnailServiceTests|MissingFilesUITests|PlaceholderZoomTests|PreviewCacheManagementTests' 复跑 52 项通过。

无旧预览时显示占位。未实际拔盘，需在 PR-04c 及后续预览升级项之后回退。

## PR-04c 响应 Finder 卸载并在文件夹旁提供单独重连入口

来源为个人分支 955458df，依赖 PR-04b 2edb6bf0。旧侧栏无法反映卷卸载。SourceVolumeMonitor 和 CatalogSession 监听卸载与唤醒，BrowserPaneController 为受影响的根显示重连按钮。重挂载不会擅自更换来源，失败时保留原引用和选择。

本次 swift build --target PhotonsUITests 构建成功，xcrun xctest 运行 FolderTreeTests、SourceVolumeMonitorTests、MissingFilesUITests 共 41 项通过。测试通过旧分支现有的 captureAnnotationCatalog 取库。

以临时目录和模拟通知覆盖，未实测外置硬盘热插拔。请先回退 PR-04d 和后续重连续做逻辑。

## PR-04d 将文件夹状态改为“已断开”和“disconnected”并适配窄侧栏

来源为个人分支 9e49f508，依赖 PR-04c cc940723。旧文案像操作指令，英文在窄栏容易被图标挤掉。BrowserPaneController 优先保留状态文字，按可用宽度决定是否显示图标，同步更新中英文资源和 FolderTreeTests。

本次 swift build --target PhotonsUITests 成功。xcrun xctest 在中文环境跑 FolderTreeTests 通过 27 项，PHOTONS_LANGUAGE=en 单跑 testOfflineRootButtonReconnectsOnlyThatFolderWithoutSelectingIt 也通过。

极窄宽度仍可仅显示图标和提示。未穷举各显示缩放比，可单独回退此文案和布局。

## PR-04e 按应用版本和构建号隔离预览与直方图缓存

来源为个人分支 5099dd0e，依赖 PR-03b fb478fc6、PR-04b 2edb6bf0。旧版预览可能在升级后复用。CatalogSession 传递包版本，ThumbnailCache、ThumbnailProvider、HistogramCache 和 PreviewHistogramService 对在线读取使用新版本。离线只允许同照片、同编辑和同方向版本的旧预览作临时占位。

本次 swift test --filter 'ThumbnailCacheTests|ThumbnailServiceTests|HistogramCacheTests|PreviewCacheManagementTests|PlaceholderZoomTests' 通过 65 项。

未打包的命令行环境不自动提供版本，测试注入版本号。回退前先撤销后台重建，否则任务完成标记失去版本隔离。

## PR-04f 每个构建首次开库时重建全部浏览预览并在重连后续做

来源为个人分支 e6eec572，另为本分支新增显式重连回归，依赖 PR-04e eb9c40c3、PR-04c cc940723 和 PR-03c 3fa861ff。仅使旧缓存失效不能覆盖折叠堆栈和离线来源。CatalogAPI 枚举全库，CatalogSession、BackgroundTasks 和 PreviewPreparation 在后台逐张处理，ThumbnailCache 仅在全部成功时保存完成标志。切库取消，重连、授权、重扫与重链可续做。沿用本分支的 refreshAvailability。

本次 swift test --filter 定向回归 142 项通过，无跳过。LibraryPreviewUpgradeTests 的五项覆盖跨构建、同构建重开、切库和清理、解码失败、文件归位与显式重连，其他覆盖 IQ4LibraryTests、IIQBayerTests、比例保护、缓存、文件夹和离线预览。git diff --check 与 12 对变更的本地化键及占位符检查通过。

使用临时库与模拟卸载，未实测热插拔或超大图库，未执行全套测试。原片不可用时保留待办，单文件缺失仍需恢复文件并重扫或重链。回退本项将停止自动重建，版本隔离仍由 PR-04e 提供。
