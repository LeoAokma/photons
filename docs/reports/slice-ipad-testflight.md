# iPad 切片与双端 TestFlight

接续 [Mac 切片导出](slice-export-options.md)。来自本次对话，基线为 SLICE-02 `c2577883`，共享切片编码为 SLICE-01 `cc7e3131`。无外部移植、PR 或 issue。使用 `git log --oneline --grep='^SLICE-0'` 定位各次改动，验证数据均为本轮实测。

| 编号 | 目标 | 依赖 | 提交 |
| --- | --- | --- | --- |
| SLICE-03 | iPad 切片构图、选项及整组导出 | SLICE-01 | `6308605f` |
| SLICE-04 | 双端版本号、专用 TestFlight 测试标记 | SLICE-02、SLICE-03 | 本节所在提交 |
| SLICE-05 | Mac 签名、上传、Developer Beta 和 Private Beta 审核 | SLICE-04 | 待实施 |
| SLICE-06 | iPad 签名、上传、Developer Beta 和 Private Beta 审核 | SLICE-04 | 待实施 |

## SLICE-03　iPad 触控工作区和导出

此前 iPad 无切片入口。`Sources/PhotonsMobile/MobileWorkspaceView.swift` 从工具菜单打开 `MobileSlices.swift`。网格仅用勾选照片，单图模式仅用当前照片。已导入图库的全景照片可参与，正在编辑的拼接方案需先导出为照片。按各自的显影、旋转和裁切计算尺寸。方向、分辨率、重采样方式应用于整批，白框按照片单独设置。预览显示分割线和带编号的子图，适配横屏和较窄窗口。

`MobileTools.swift` 将常规表单的 HDR/SDR、格式、质量、TIFF 位深和压缩控件提取为共用组件。切片不再缩放，不提供线性 DNG。可选格式来自本机编码器，切片另有色彩空间、位深、HDR 类型、元数据、水印和总容量估算。沿用 Mac 切片的 JPEG、95%、sRGB、HDR 和关闭原片元数据的初值。iPad 原片保存在受管理的图库内，默认使用「文件」中应用的 Exports，也可选择其他父文件夹。每张原片独立成组，保留 `slices.json` 和三位编号。避免将每张切片单独导回图库。显示文件示例，父目录相同且同名时阻止写入，已有组先询问替换。

`MobileWorkspaceModel.swift` 用原任务状态管理进度和取消，并持有目录访问权限。`MobileEngine.swift` 串行解码并按原片和裁切后像素分别估算内存，复用共享的整张重采样、映射、分片和安全替换逻辑。界面通过原有 `.slices` 权限确认。相关文件还包括中英文资源、`docs/ipad-preview.md` 和 `Apps/iPad/Tests/{IPadEngineTests,IPadUITests}.swift`。单独回退会移除 iPad 切片入口，不影响已导出文件和 Mac 切片。

### 验证记录

本机 iPad Pro 11-inch (M5) 模拟器。使用以下基准命令并以 `-only-testing:PhotonsIPadTests/IPadEngineTests/<方法>` 或 `-only-testing:PhotonsIPadUITests/IPadUITests/<方法>` 指定用例。

```sh
xcodebuild -project Apps/iPad/PhotonsIPad.xcodeproj -scheme 'Photons iPad Preview' \
  -configuration Debug -derivedDataPath .build/ipad \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' \
  -disableAutomaticPackageResolution -parallel-testing-enabled NO test
```

- 首轮 iPad 引擎 3/4 通过，界面 1/2 通过。ISO 增益图 HEIC 在 ImageIO 最后写入时报 -16990。另一次编码试验启动同一模拟器时中断了界面用例，单独复跑双选、切换 PNG 和取消返回已通过。查看测试截图后将确认按钮与容量估计固定在面板底部。
- 临时以 128 × 96 线性小图直接调用编码器，复现 ISO RGB 及 ISO 单通道增益图在 JPEG、HEIC、AVIF 的写入错误，普通 SDR 和支持 PQ 的格式均可写出。Core Image 的 Apple 增益图在 JPEG 和 HEIC 可写且能回读。故 iPad 切片使用 Apple 增益图，AVIF HDR 限定为 PQ、HLG。Mac 路径不变。临时探针不入库。
- 复测加 `-xcconfig Apps/iPad/Studio.xcconfig PHOTONS_OPEN_TESTFLIGHT=0.4.5-4 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PHOTONS_TEST_OPEN_EXPORTS' PHOTONS_INCLUDE_BOSTON_SAMPLES=NO`，使用此时工程已有的（4）号，仅在模拟器运行。回读包为 `com.leoaokma.photons`、`0.4.5`、`4`、`0.4.5-4`，引擎 5/5、界面 3/3 通过，无跳过。
  - 引擎包括 `testSliceBudgetAndPreflightRejectBeforeRenderingOrWriting`、`testSliceExportWritesHDRAndSDRGroupsAndProtectsCancelledReplacement`、`testSliceOutputSettingsRespectContainerAndDepth`、`testSliceSourcesUseUprightDimensionsAndEachPhotosEdits` 和 `testTIFFCompressionOnPhotoExport`。从 DNG 实际写出并回读 HDR HEIC、16 位 SDR PNG，测试取消替换和保留无关文件。
  - 界面包括 `testPhotoExportShowsSampledEstimateAndRespondsToFormat`、`testSliceExportShowsOptionsAndCancelsBackToComposition` 和 `testSliceConfirmWritesGroupWithOpenBeta`。通过图库样片确认导出、重开、取消替换、检查零交易。使用 `xcrun simctl get_app_container` 查找测试产物，清单为 SDR，两个 PNG 的 IHDR 均为 1800 × 2400、16 位。
- 随后处理取消最后一个勾选后编辑器仍保留旧照片、单图模式仍有其他照片勾选和部分完成后的取消提示。网格与单图入口各取对应照片，失败或取消会告知已完成组数。
- 最后一轮同一 Studio 模拟器配置，新增 `testSliceTargetsMatchGridAndSingleView` 和 `testSliceDefaultJPEGIncludesHDRAndNoSourceMetadata`，同时复跑两个切片界面用例。4/4 通过，无跳过。实测默认 JPEG 95% 有 Apple HDR 辅助图，核对了横屏构图及选项框的 XCTest 截图。本次共 10 项不同的引擎和界面用例通过。中英文 64 个切片键及占位符一致，`git diff --cached --check` 通过。未测试真机、第三方云盘授权、所有分屏尺寸或完整套件，尚未在此提交上传。

## SLICE-04　双端 0.4.5（6）和测试包限定

依赖 SLICE-02 `c2577883` 与 SLICE-03 `6308605f`。上一轮双端 TestFlight 记录为 0.4.5（4），Mac 本地包为（5）。在 `scripts/App-Info.plist`、`Apps/iPad/PhotonsIPad.xcodeproj/project.pbxproj` 的 Debug 和 Release 统一到（6）。内置浏览器初次核对时显示 Apple 登录，构建号依据仓库记录和本地已签包递增。

`PhotonsWorkspaceUI/PhotonsSubscriptions.swift`、`scripts/testflight.py` 和各自单测沿用上一轮双端测试约定。本轮只对包标识 `com.leoaokma.photons`、版本号、构建号和 `PhotonsOpenTestFlight=0.4.5-6` 全部匹配的包开放免订阅导出。未给预览包或本地版新增豁免。归档命令需显式传入 `PHOTONS_OPEN_TESTFLIGHT=0.4.5-6`。更新 `docs/testflight.md`。此归档仅供 TestFlight，不能选作正式上架包。回退代码不会改变已安装或已上传的应用，恢复订阅须使用新的构建号且去掉标记。

本轮验证均通过，无跳过。未进行线上内购、全量测试或真机安装。

- `plutil -lint scripts/App-Info.plist Apps/iPad/PhotonsIPad.xcodeproj/project.pbxproj` 两份均合法。`python3 -B -m unittest discover -s scripts/tests -p test_testflight.py` 12/12 通过。
- `PHOTONS_LANGUAGE=zh-Hans swift test --disable-automatic-resolution --filter PhotonsSubscriptionTests` 11/11 通过，含标记与包标识不匹配的拒绝测试。
- 沿用 SLICE-03 的 Studio 模拟器命令，标记改为 `0.4.5-6`，仅运行 `testOpenBetaExportsWithoutStoreOrSubscriptionControls`，1/1 通过，无交易且可导出。回读测试宿主为 Studio、0.4.5（6）和匹配的测试标记。`git diff --cached --check` 通过。
