# Photons Studio 0.3.6（2）TestFlight

源码包含 LCC 白平衡修复 `d6d0e17f` 和 Mac 预览黑块修复 `413da456`。延续 0.3.6 版本列，以新构建号发布。本次目标为 macOS 与 iPad 向 Developer Beta、Private Beta 两组分发。

| 编号 | 验收 | 依赖 |
| --- | --- | --- |
| TF0362-VERSION | 两端默认构建号为 2 | 两项修复 |
| TF0362-MAC | Mac 分发签名归档与 Apple 上传回执 | TF0362-VERSION |
| TF0362-IPAD | iPad 分发签名归档与 Apple 上传回执 | TF0362-VERSION |
| TF0362-GROUP | 保存测试说明并向 DB、PB 分发两份构建 | 两端上传和处理 |

## TF0362-VERSION

在 Mac 的 scripts/App-Info.plist 与 iPad 的 Debug / Release target 配置中把 CFBundleVersion 从 1 递增到 2。市场版本维持 0.3.6。Mac 打包器从同一 plist 取默认值。`plutil -lint` 对项目及 plist 通过，读取 Mac 构建号为 2；打包器 test_testflight.py 的 10 项测试通过，无跳过。该项提交以 `git log -1 --grep='^TF0362-VERSION '` 定位。无外部移植或 PR。已上传的构建号无法通过回退源码重新使用。

## TF0362-IPAD · iPad 上传

归档基于 TF0362-VERSION（`101bfc7e`），位于 `.build/testflight-036-2/Photons-Studio-iPad-0.3.6-2.xcarchive`。分发标识符为 `com.leoaokma.photons`，主程序 UUID 为 `2E7054F1-51BC-3809-AB75-B623CD5BCE95`。`python3 local/testflight-036-2/verify.py ios local/testflight-036-2` 核对版本、签名、调试符号和 9 份内置 LCC，检查通过。iPad 归档通过设备系列、最低系统版本和分发描述文件检查。

纽约时间 2026-12-10 01:27:47，`xcodebuild -exportArchive` 返回 `Upload succeeded` 和 `EXPORT SUCCEEDED`。使用既有的 `local/testflight-035-26/ios-upload.plist`，Apple 接收的构建号为 2。日志在 `local/testflight-036-2/ios-upload.log`。本次未从 TestFlight 安装，两组分发状态单独核验。回退本地记录不会撤回已经上传的归档。提交以 `git log -1 --grep='^TF0362-IPAD '` 定位。

## TF0362-MAC · macOS 上传

归档基于 TF0362-VERSION（`101bfc7e`），位于 `.build/testflight-036-2/Photons-Studio-Mac-0.3.6-2.xcarchive`。分发标识符为 `com.leoaokma.photons`，主程序 UUID 为 `5458D244-D245-3016-A5AD-DA00279CF87C`。`python3 local/testflight-036-2/verify.py macos local/testflight-036-2` 核对版本、签名、调试符号和 9 份内置 LCC，检查通过。Mac 沙盒诊断成功运行全景 worker，主程序与四个 helper 的 dSYM 全部匹配。另已打开本地 Mac 试用版，窗口显示 101bfc7。

纽约时间 2026-12-10 01:28:53，`xcodebuild -exportArchive` 返回 `Upload succeeded` 和 `EXPORT SUCCEEDED`。使用既有的 `local/testflight-035-26/macos-upload.plist`，Apple 接收的构建号为 2。日志在 `local/testflight-036-2/macos-upload.log`。本次未从 TestFlight 安装，两组分发状态单独核验。回退本地记录不会撤回已经上传的归档。提交以 `git log -1 --grep='^TF0362-MAC '` 定位。

## TF0362-GROUP · 两端 Developer Beta 与 Private Beta 分发

依赖 macOS 上传 `12b5b10d`、iPad 上传 `77a411be`，版本提交为 `101bfc7e`。2026-12-10 在内置浏览器的 App Store Connect 中确认两份 build 2 处理完毕。两端分别保存了中英双语 What to Test。iPad 说明覆盖现场白板、拍摄白点和 TIFF 导出，Mac 说明另含黑块复现与截图反馈。每个平台在同一操作中勾选两个组，保留 Automatically notify testers，提交 Beta App Review。

两份构建详情均显示 Groups (2)。重新加载 DB、PB 的 Builds 表格，按平台与 build 2 的详情链接核对如下。

| 构建 | Developer Beta（内部，5 位） | Private Beta（外部，1 位） |
| --- | --- | --- |
| [Mac 0.3.6（2）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/dc0dbb64-e9ac-42e2-bc40-67bbb8a13374) | Testing | Waiting for Review |
| [iPad 0.3.6（2）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/ios/19137180-dfae-4a61-8251-e216af144efa) | Testing | Waiting for Review |

[Developer Beta 构建列表](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/80db453c-65e8-44c3-a63e-7a1e5f461aa9/builds) · [Private Beta 构建列表](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/f5df1ef4-8e90-459a-9fb3-8b23a2f39624/builds)。外测可安装时间取决于 Apple 审核，未检查测试者设备是否收到通知或安装。Mac 构建详情已在内置浏览器打开并保留。分发记录可用 `git log -1 --grep='^TF0362-GROUP '` 定位。回退本记录不会取消分发。
