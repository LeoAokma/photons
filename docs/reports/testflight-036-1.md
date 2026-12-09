# Photons Studio 0.3.6（1）LCC 与双平台构建

| 追踪编号 | 独立交付 | 依赖 |
|---|---|---|
| LCC-XBACK-01 | Mac 和 iPad 跨后背校正前确认 | SENSOR-01、SENSOR-02 |
| LCC-IQ4-01 | 60XL、43XL 实测校验和两端内置资源 | SENSOR-02 |
| LCC-TIFF-01 | 单张 RGB TIFF 读取实测 RGB 标定 | SENSOR-01，LCC-IQ4-01 提供验收配置 |
| TF-036-VERSION | 双平台默认版本 0.3.6（1） | 本次发布约定 |
| TF-036-MAC | Mac 分发签名的本地归档与资源校验 | 上述三项 |
| TF-036-IPAD | iPad 分发签名的本地归档与资源校验 | 上述三项 |

## LCC-XBACK-01 · 跨后背校正确认

Mac 与 iPad 的单张、全景校正入口显示标定后背和目标后背，支持取消或继续。同一型号的已知别名按同一后背处理。同意仅对当前配置和输入有效。渲染与定位使用目标的物理尺寸、标定的实际覆盖和可用的测量空间，借用配置时关闭止点尺寸微调。后背同意状态不随配置文件保存。跨后背的颜色和暗角补偿效果仍受两台后背特性影响。

实现涉及 PhotonsPanorama、PhotonsWorkspaceUI、PhotonsUI、PhotonsMobile 及双语资源。依赖型号预设 `1cdf19a8` 和旧标定几何读取 `5c4a284b`。本项提交由 `git log -1 --grep='^LCC-XBACK-01 '` 定位。

本次 Mac Release 使用 IQ4 实拍 DNG 跑 LCCCrossBodyTests、LCCLegacySensorGeometryTests、StandaloneLCCPreviewTests、LCCPostProcessTests、PanoramaManualLCCTests，27 项中 21 项通过、6 项外部夹具跳过。补入 CFV 原片单跑 StandaloneLCCPreviewTests，3 项全部通过，含上轮跳过的 2 项。Mac 实际窗口显示 CFV 和 IQ4 两个后背及两个操作，点继续后产生校正预览。iPad 模拟器 Debug 构建成功。此项未在实体 iPad 操作警告框。回退本项会恢复跨后背拒绝行为。

## LCC-IQ4-01 · IQ4 150MP 的两份内置 LCC

依赖 SENSOR-02（`5c4a284b`）。两端的工厂目录由 7 份增加到 9 份。配置沿用摄影者的 UUID 和 Alpa 12 Plus 机身记录，镜头名称依照现有大小写规范。f/11 由用户确认。材料没有说明中心滤镜型号。

| 资源 | 实测横幅白板 | 文件中逐帧记录的曝光 | 修订 |
|---|---:|---|---|
| `60xl-iq4-150mp.photonslcc` | 25 | 0.47 s，ISO 100 | 全部为 14204 × 10652 像素。把误填的 43.8 × 32.9 mm 改为 53.4 × 40 mm，同步调整 CFA 和 RGB 网格的毫米坐标 |
| `43xl-iq4-150mp.photonslcc` | 44 | 0.50 s，ISO 100 | 旧版 54 × 40 mm 通过现有迁移转换为实际尺寸。经用户确认，P0007776 横移改为 +5 mm，P0007781 保留 −5 mm |

方向核查按右／上为正，在公共像圈位置比较白板。用 1.5 mm 网格采样，去除边缘 1.4 mm 和低于各帧亮区 5 EV 的点。每对重叠白板先减去其亮度差中位数，取绝对偏差的第 75 百分位，再对有效帧对取中位数。这一步排除整张白板的亮度差，只用于比较方向。60XL 的 275 对在原方向为 0.0104 EV，左右镜像为 0.5625、上下镜像为 0.2771、旋转 180° 为 0.6154 EV。RGB 实测网格分别为 0.0118、0.5627、0.2758、0.6158 EV。将任一张单独水平、垂直或双轴翻转都未改善其与其他帧的一致性。另测交换轴及正负 90°，误差均超过 0.45 EV。43XL 的 P0007776 与其余白板比较，改标前后从 0.3973 降到 0.0215 EV，RGB 从 0.4002 降到 0.0245 EV。

另用重叠处绿色通道的中位数差估计每张整幅亮度，60XL 约相差 1.37 EV，43XL 为 0.56 EV。每组内快门和 ISO 完全一致，按用户要求保留原始曝光。独立解压两份输入与成品，69 张的 CFA、RGB 采样、标准误、缩略图、曝光和帧 ID 逐项一致。此检查使用标定文件中的实测数据，未取得 60XL 的独立场景原片评估成像效果。

| 镜头 | 收到的文件 SHA-256 | 内置成品 SHA-256 |
|---|---|---|
| 60XL | `5ac4908e0afb95620630ee11ddeabd41614fd3040075ba822f2a19701223ba16` | `ffec5024b82f42279a8a09c44c64f34530308c61040e5e46c49506ea8af56aca` |
| 43XL | `1362618edcd3ae4a92a55f591c4bd31304597a21c3c083c0b18baf535646b74d` | `f43457c4bc6b1e0a44c6961fe841433b31bcc550417eed63e7f08cc099e666ab` |

PhotonsPanorama 的资源目录、LCCProfileStore 和 LCCProfileTests 包含这项变化。对规范化解码结果计算摘要。由导入流程重编码的原始配置也能升级，用户编辑过的配置保留。Release 的 43XL 配置在原始 IIQ 和全尺寸 Bayer DNG 上均得到 100% 覆盖的有效预览。提交以 `git log -1 --grep='^LCC-IQ4-01 '` 定位。

本次 Release 运行 LCCProfileTests 与 LCCBundledEdgeTests，第一轮 10 项通过、1 项按需生成夹具跳过。补充原始两份文件后，新加的旧配置导入升级／编辑保护 XCTest 通过。

## LCC-TIFF-01 · 单张 RGB TIFF 的配置校正

在 IQ4 全尺寸 Capture One TIFF 上复现了第二个故障。型号与画幅已正确匹配，单张入口随后尝试读取 Bayer 通道。两端的共用几何入口现在识别 ImageIO 解码为 RGB TIFF、画幅比例吻合且尺寸已知的单张照片。沿用现有线性 RGB 实测校正和导出记录，按传感器毫米覆盖处理等比缩小的图。已有拼接清单优先。此路径要求配置含有渲染 RGB 实测网格；外部裁切缺少坐标时无法还原原始像圈位置。

涉及 PhotonsPanorama 的 PanoramaSource、PanoramaManifest、LCCSensorFormat 和 IQ4 夹具测试。依赖 SENSOR-01、SENSOR-02。LCC-IQ4-01（`8e2673ef`）提供内置配置，LCC-XBACK-01（`a03d31c4`）提供跨后背确认。Release XCTest `testIQ4UserProfileAndSceneInputs` 用全／半尺寸 TIFF 实际估算位置并生成预览，两个都取得 100% 覆盖，结果保留尺寸及 RGB 校正记录。同次测试的全／半尺寸 Bayer DNG 和原始 IIQ 也通过。iPad 模拟器构建成功。回退此项将恢复单张 TIFF 的旧路由。提交通过 `git log -1 --grep='^LCC-TIFF-01 '` 定位。

## TF-036-VERSION · 发布版本号

基础源码含 LCC-XBACK-01（`a03d31c4`）、LCC-IQ4-01（`8e2673ef`）和 LCC-TIFF-01（`6a3e6105`）。在 Mac 的 App-Info.plist、TestFlight 本地打包默认参数和 iPad 的 Debug／Release 配置统一设置 0.3.6（1）。Mac 的构建号读取同一 Info.plist；显式命令行和环境覆盖仍然生效。

本次两份配置文件通过 plutil 检查。iPad Studio Release 的 xcodebuild -showBuildSettings 显示版本 0.3.6、构建号 1、标识符 com.leoaokma.photons。Mac plist 实际读取为 0.3.6（1），打包脚本的 10 项 Python 单元测试通过。该提交通过 `git log -1 --grep='^TF-036-VERSION '` 定位。上游资源回归最终共 12 项，11 项通过，1 项显式重新生成工厂资源的用例跳过。

## TF-036-IPAD · iPad 分发归档

源码版本 `b34aa6db`。以 Studio.xcconfig 对通用 iOS 设备运行 Release archive，关闭 Boston 样片打包，结果 ARCHIVE SUCCEEDED。产物位于 `.build/testflight-036-1/Photons-Studio-iPad-0.3.6-1.xcarchive`。应用读取为 Photons Studio 0.3.6（1）、com.leoaokma.photons，仅 iPad，最低 iPadOS 18。

对归档执行 codesign 严格递归检查，核对 App Store 分发描述文件、签名团队、主程序与 dSYM 的 UUID（`258C602A-5A97-399C-9FB8-E9D27C3C0306`）。9 个 LCC 文件与源码逐份 SHA-256 相同。包内未发现 RAW 样片和 dnglab，Mac 的 IIQ 解码工具没有进入 iPad 归档。未在实体 iPad 安装。此项仅生成本地归档，未上传苹果。提交可用 `git log -1 --grep='^TF-036-IPAD '` 定位。

LCC-TIFF-01 后续完整筛选回归共 16 项，12 项通过，4 项外部拼接夹具跳过。用 Mac 的实际校正窗口模型加载新内置 43XL，两张 Capture One TIFF 均自动估算位置并生成 100% 覆盖预览，分别保留 14204 × 10652 与 7102 × 5326 像素。

## TF-036-MAC · macOS 分发归档与本地应用

`swift build -c release` 成功。分发归档位于 `.build/testflight-036-1/Photons-Studio-Mac-0.3.6-1.xcarchive`，版本 0.3.6（1），com.leoaokma.photons。构建标记 `ab02420` 至功能源码 `b34aa6db` 仅差 iPad 归档记录。严格递归签名、分发证书、描述文件、主程序与四个 helper 的 dSYM UUID 核对通过。主程序 UUID 为 `9A04DC2B-0BD7-34AD-9693-920F862A97EA`。沙盒诊断成功运行全景 worker。9 份标定的 SHA-256 与源码和 iPad 产物逐个匹配，包内无测试 RAW。

另已安装并启动开发用应用 `~/Applications/Photons Studio 0.3.6 (1) Local.app`，核对版本、开发标识符 com.nousresearch.photons、签名及 9 份内置配置。分发审查未包含在此步骤。该项提交可用 `git log -1 --grep='^TF-036-MAC '` 定位。[本机核查脚本和实测数据](../../local/testflight-036-1/profile-audit/)与[两端归档校验结果](../../local/testflight-036-1/)保存在发布工作目录。

| 本次提交 | 独立改动 |
|---|---|
| `a03d31c4` | LCC-XBACK-01，跨后背确认 |
| `8e2673ef` | LCC-IQ4-01，内置两份校验后的 IQ4 配置 |
| `6a3e6105` | LCC-TIFF-01，单张 RGB TIFF 校正 |
| `b34aa6db` | TF-036-VERSION，双平台版本与构建号 |
| `ab02420f` | TF-036-IPAD，iPad 归档核验 |
| `git log -1 --grep='^TF-036-MAC '` | TF-036-MAC，Mac 归档和本地安装核验 |

Mac 单张沙盒导入修复（`8b2898c8`）、型号画幅预设（`1cdf19a8`）及旧配置尺寸迁移（`5c4a284b`）也在本版内。见[导入复现记录](macos-single-photo-import.md)和[后背尺寸核对记录](digital-back-sizes.md)。

## Developer Beta 分发（2026-12-09）

| 追踪编号 | 交付 | 前序依赖 |
|---|---|---|
| TF-036-DEV-MAC | 上传 macOS 0.3.6（1） | TF-036-MAC（`e1ffb6e0`） |
| TF-036-DEV-IPAD | 上传 iPad 0.3.6（1） | TF-036-IPAD（`ab02420f`） |
| TF-036-DEV-GROUP | 在 Developer Beta 群组核实两端可测试状态 | 两个平台上传并完成 Apple 处理 |

### TF-036-DEV-MAC · macOS 上传

重新运行 `python3 local/testflight-036-1/verify.py macos local/testflight-036-1` 核对已归档的版本、签名、调试符号和 9 份 LCC，退出码为 0。使用 `xcodebuild -exportArchive` 和已有的 `local/testflight-035-26/macos-upload.plist` 上传该归档，保留指定构建号。Xcode 在纽约时间 11:34:41 返回 `Upload succeeded` 和 `EXPORT SUCCEEDED`。内置浏览器的 macOS Build Uploads 显示 0.3.6（1）进入 Processing。上传日志保存在 `local/testflight-036-1/macos-upload.log`。提交可用 `git log -1 --grep='^TF-036-DEV-MAC '` 定位。

### TF-036-DEV-IPAD · iPad 上传

对 iPad 归档运行 `python3 local/testflight-036-1/verify.py ios local/testflight-036-1`，版本、签名、符号和 9 份 LCC 核对通过。使用 `xcodebuild -exportArchive` 和 `local/testflight-035-26/ios-upload.plist` 上传原归档。Xcode 在纽约时间 11:34:52 返回 `Upload succeeded` 和 `EXPORT SUCCEEDED`。内置浏览器的 iOS Build Uploads 显示 0.3.6（1）进入 Processing。上传日志保存在 `local/testflight-036-1/ios-upload.log`。提交可用 `git log -1 --grep='^TF-036-DEV-IPAD '` 定位。

### TF-036-DEV-GROUP · Developer Beta 内部测试

依赖 macOS 上传 `df780c2d` 和 iPad 上传 `b3899ba7`。在内置浏览器中分别打开两份构建，各自只勾选 Developer Beta 并添加。重新加载群组的 Builds 页面，5 位内部测试者可用，以下两行均显示 Testing，有效期均显示剩余 90 天。[Developer Beta 构建列表](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/80db453c-65e8-44c3-a63e-7a1e5f461aa9/builds)

| 平台 | 构建 | 群组状态 |
|---|---|---|
| macOS | [0.3.6（1）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/ebd9d654-6ec5-48ab-af06-2d87743a17af) | Testing |
| iPad（App Store Connect 列为 iOS） | [0.3.6（1）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/ios/e23bf42a-d65c-4909-94f6-9f97136c9cfa) | Testing |

本次核验止于 Apple 确认可安装，未在实体设备从 TestFlight 安装。群组记录提交可用 `git log -1 --grep='^TF-036-DEV-GROUP '` 定位。
