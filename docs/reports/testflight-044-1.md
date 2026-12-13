# Photons Studio 0.4.4（1）临时开放 TestFlight 导出

在 `codex/storekit-basic-omni` 的 `df098e9a`（0.4.3 build 1）基础上继续。双端使用同一组 Apple 商品，详见[原订阅报告](subscriptions-043.md)。本次不调整商品、价格、协议和已有购买记录。各提交由下列唯一追踪编号及 Git 标题定位，均为独立改动，无外部移植、PR 或 issue。

原计划使用 0.4.3（2）。确认两端 0.4.3（1）在 PB 仍为 Waiting for Review 后，依据 [Apple 的外测说明](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers)改用 0.4.4（1）以便独立送审。保留初始追踪编号 TF0432。

|编号|目标|依赖|
|---|---|---|
|TF0432-OPEN `644b7448`|专用测试包免购买直接导出，常规包保留内购|df098e9a|
|TF0432-BUILD `c4b4470e`|Mac 和 iPad 同步为 0.4.4（1）|OPEN|
|TF0432-MAC `c4a22714`|Mac 签名、归档核验和上传|BUILD|
|TF0432-IPAD `aa6b79de`|iPad 签名、归档核验和上传|BUILD|
|TF0432-VERIFY|保存本轮测试说明、分组及核对 Apple 端状态|MAC、IPAD|

本次切换通过专用签名包实现。**请勿将 0.4.4（1）选作正式上架构建**。升级到这个包才会开放导出，已安装的 0.4.3（1）无法远程切换。下个构建默认恢复订阅。详见[打包说明](../testflight.md)。

## TF0432-OPEN 在专用测试包免订阅开放所有照片导出

依赖 df098e9a。原测试包因 Apple 内购暂不可用而拦住导出。PhotonsWorkspaceUI 仅在签名包内 PhotonsOpenTestFlight、市场版本、构建号同时匹配 0.4.4（1）时，跳过 StoreKit 监听、查询和购买提示。普通、社交切片、单张 LCC、全景均按已有逻辑导出，不写入虚构权益。PhotonsUI 与 PhotonsMobile 隐藏订阅入口和 Omni 标签。Mac 打包脚本与 iPad Info.plist 仅在打包时读取标记。

本次 swift build -c release --target PhotonsUITests -Xswiftc -enable-testing 成功。xcrun xctest 运行 PhotonsSubscriptionTests 6、SocialMediaSliceWindowTests 4、PanoramaBackgroundExportTests 1、ExportSheetLayoutTests 3 项，14/14 通过。python3 -m unittest discover -s scripts/tests -p test_testflight.py 11/11 通过。iPad Pro 11 M5 模拟器用 MARKETING_VERSION=0.4.4 预验证。开启 PHOTONS_OPEN_TESTFLIGHT=0.4.4-1，测试目标启用 PHOTONS_TEST_OPEN_EXPORTS，testOpenBetaExportsWithoutStoreOrSubscriptionControls 和 testExportedPanoramaLocksOnlyTheTwoShiftFields 通过，实际生成照片和接片，交易数均为零。不带标记时 testPhotonsSubscriptions、testBasicPurchaseResumesOneStandardExport 均通过，正常购买恢复导出。两个模拟包 Info.plist 分别为指定值和空字符串。未测真实设备。该开关对专用归档始终有效，不能作为正式商品构建。回退时使用新版本省略标记，线上商品无需改动。

## TF0432-BUILD 将开放测试的双端版本更新到 0.4.4（1）

依赖 TF0432-OPEN（644b7448）。旧版 0.4.3（1）仍在等待外测审核。更新 scripts/App-Info.plist 及 iPad 工程两项配置的市场版本，构建号为 1。保留原构建与测试组。

本次 plutil -lint 校验两份 plist 与工程文件通过。回读两个平台均为 0.4.4（1），test_testflight.py 11/11 通过。此项未上传。回退版本号不能重复使用 Apple 端构建。

## TF0432-IPAD 核对 iPad 免订阅分发包并上传 TestFlight

依赖 TF0432-BUILD（c4b4470e）。使用 xcodebuild archive、Studio.xcconfig 与 iPad 专用 App Store 配置，关闭 Boston 样片。归档为 .build/testflight-044-1/Photons-Studio-iPad-0.4.4-1.xcarchive，主程序 UUID 为 5CBCE590-0402-371E-9076-5D0ED46532DD。

本次 verify.py 从签名包读回 com.leoaokma.photons、0.4.4（1）、PhotonsOpenTestFlight=0.4.4-1。Apple Distribution 签名、描述文件、dSYM、11 份标定 SHA-256 均符合预期。未夹带测试 RAW、StoreKit 测试商品及测试包。xcodebuild -exportArchive 使用 local/testflight-035-26/ios-upload.plist，禁止自动改号，纽约时间 2026-12-13 13:29:33 收到 Upload succeeded 与 EXPORT SUCCEEDED。日志位于 local/testflight-044-1/ios-upload.log，核验结果见 local/testflight-044-1/ios-verified.json。尚未验证真机，本地回退不会撤销已上传的包。

## TF0432-MAC 核对 Mac 免订阅分发包并上传 TestFlight

依赖 TF0432-BUILD（c4b4470e）。使用 swift build -c release、archive-mac.py 和 scripts/testflight.py 打包，沙盒全景 worker 和四个辅助程序的 dSYM 检查通过。归档为 .build/testflight-044-1/Photons-Studio-Mac-0.4.4-1.xcarchive，主程序 UUID 为 D0167CB1-5229-3ADC-9267-729F0234C547。

本次 verify.py 从签名包读回 com.leoaokma.photons、0.4.4（1）、PhotonsOpenTestFlight=0.4.4-1。Apple Distribution 签名、描述文件、dSYM、11 份标定 SHA-256 均符合预期。未夹带测试 RAW、StoreKit 测试商品及测试包。xcodebuild -exportArchive 使用 local/testflight-035-26/macos-upload.plist，禁止自动改号，纽约时间 2026-12-13 13:29:55 收到 Upload succeeded 与 EXPORT SUCCEEDED。日志位于 local/testflight-044-1/macos-upload.log，核验结果见 local/testflight-044-1/macos-verified.json。尚未验证真机，本地回退不会撤销已上传的包。

## TF0432-VERIFY 核验两端开放导出测试包的分组和审核状态

依赖 TF0432-IPAD（aa6b79de）与 TF0432-MAC（c4a22714）。纽约时间 2026-12-13 在内置浏览器核实 App Store Connect 两端均从 Processing 变为 Complete，版本 0.4.4（1）为 Ready to Submit。分别写入并重新加载核对双语 What to Test，说明本轮免购买导出和从旧版更新。两端均勾选 Developer Beta、Private Beta 与自动通知，提交 TestFlight Beta App Review。

两份构建的 Groups (2) 均显示内部 5 人、外部 2 人。分别打开两个组的 Builds 列表，依据各构建链接与平台复核，DB 两端都是 Testing，PB 两端均为 Waiting for Review。未提交 App Store 上架，未使旧包过期。尚未验证 PB 审核结果、个人设备安装或通知到达。回退文档不会取消 Apple 端分发。

|构建|[Developer Beta](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/80db453c-65e8-44c3-a63e-7a1e5f461aa9/builds)|[Private Beta](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/f5df1ef4-8e90-459a-9fb3-8b23a2f39624/builds)|
|---|---|---|
|[iPad 0.4.4（1）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/ios/48dd51d3-30a5-45be-a4cb-62525ef32dda)|Testing|Waiting for Review|
|[Mac 0.4.4（1）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/d7c7a0f6-50ac-4594-a4b3-5dfba9b5820f)|Testing|Waiting for Review|

本条记录的提交由 `git log -1 --grep='^TF0432-VERIFY '` 定位。
