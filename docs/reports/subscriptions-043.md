# Photons Studio 双端订阅和 TestFlight 0.4.3

起点为 `ac6a23f8`（0.4.0 build 2）。分支 `codex/storekit-basic-omni`。本系列为本地新实现，无外部移植、PR 或 issue。提交用唯一追踪编号与 Git 标题关联，后续记录补写对应哈希。

|编号|验收目标|依赖|
|---|---|---|
|SUB-01 `d3a7861c`|双端统一 Apple 权益和商品目录|起点|
|SUB-02 `fa39a91e`|0.4.1 双端订阅界面与购买恢复|SUB-01|
|SUB-03 `2008c5d6`|Mac 照片导出按功能检查权益|SUB-02|
|SUB-04 `b1777c07`|iPad 照片导出按功能检查权益|SUB-02、03|
|SUB-05 `1bf9767d`|0.4.2 关闭前提醒未导出接片|SUB-03、04|
|TF043-TEST `40b402a3`|Xcode StoreKit 模拟交易回归|SUB-01 至 05|
|TF043-BUILD `ebf5e184`|0.4.3（1）双端版本与发布前验证|TF043-TEST|
|TF043-IPAD `f36e4273`|iPad 归档、签名、上传|TF043-BUILD|
|TF043-MAC `b364703f`|Mac 归档、签名、上传|TF043-BUILD|
|TF043-STORE `caf3fa1c`|Apple 订阅组与分区定价|SUB-01、TF043-TEST|
|TF043-VERIFY|Apple 处理、商品与测试组核对|MAC、IPAD、STORE|

## SUB-01 共享权益

在 PhotonsWorkspaceUI 的 PhotonsSubscriptions 中定义体验、Basic、Omni 三种权限。仅接受 Apple 签名验证通过的在册商品。一个订阅组 Photons Studio，产品前缀 com.leoaokma.photons，后缀为 basic.monthly、basic.yearly（等级 2）和 omni.monthly、omni.yearly（等级 1）。在 Mac AppDelegate 和 iPad MobileWorkspaceView 启动监听，在前台刷新。导出时重读 StoreKit 当前权益，离线沿用 StoreKit 在本机提供的验证结果，不依赖价格列表。恢复购买仅由用户发起。Tests/StoreKit/Photons.storekit 的美元价格仅用于 Xcode 测试，不参与生产构建或定价。

本次 swift build -c release --target PhotonsWorkspaceUI 及 swift build -c release --target PhotonsUITests -Xswiftc -enable-testing 成功。xcrun xctest -XCTest PhotonsUITests.PhotonsSubscriptionTests .build/release/PhotonsUITests.xctest 通过 2/2。独立命令行 SKTestSession 探针缺少 Xcode 测试宿主，无法启动，交易测试移至 TF043-TEST。未验证真实账号跨设备同步和离线续订。回退前应先撤销依赖此模块的改动。

## SUB-02 在 Mac 应用菜单和 iPad 设置中提供订阅与恢复购买

依赖 SUB-01（d3a7861c）。原先没有用户购买入口。PhotonsSubscriptionView 使用 Apple 原生订阅控件和当前商店价格，显示双端方案、当前权益、管理订阅和主动恢复。处理商品缺失、重试、待批准及取消。AppMenu、SubscriptionWindow 和 MobileSettingsWorkspace 接入中英文界面。双端版本为 0.4.1（1）。

本次 swift build -c release --product Photons -Xswiftc -enable-testing 和 xcodebuild build（iPad Pro 11 M5 模拟器）成功。plutil 校验通过，test_testflight.py 10/10 通过。未验证真实购买或商店商品可用性。回退时先撤销后续导出入口。

## SUB-03 在 Mac 确认导出时检查 Basic 或 Omni 并保留会话

依赖 SUB-02（fa39a91e）。此前确认即执行。PhotoExportAuthorization 由单个表单持有，在 ExportSheet、SocialMediaSliceWindow 检查普通或切片导出的 Basic 要求。PanoramaExport 为单张 LCC 和多张接片指定 Omni，在工作区和导出按钮标注。取消、关闭或重复点击不启动任务，获准后等订阅界面退出再做原有写回及后台导出。不限制标定文件管理、预览和已导出照片的常规编辑。

本次初次构建与测试改写重叠，测试无法读取 private check。改为模块内只读并重建，swift build -c release --target PhotonsUITests -Xswiftc -enable-testing 通过。xcrun xctest 运行 PhotonsSubscriptionTests 4、ExportSheetLayoutTests 3、SocialMediaSliceWindowTests 4、PanoramaBackgroundExportTests 1 项均通过。ExportSheetSizingTests 默认英文环境下 7 处中文断言失败，以 PHOTONS_LANGUAGE=zh-Hans 重跑 16/16 通过。未验证真实账号付款。回退前先撤销调用共享授权的 SUB-04。

## SUB-04 在 iPad 导出前检查订阅并允许返回接片预览

依赖 SUB-02 和 SUB-03（2008c5d6）。MobileExportSheet 以前直接写回位置和文件。现在普通导出用 Basic，单帧 LCC 和多帧接片均用 Omni。MobilePanoramaWorkspace 与确认按钮标注 Omni，继续使用既有预览分辨率。取消保留导出表单与拼接结果。

本次 xcodebuild test 在 iPad Pro 11 M5 模拟器通过新 UI 测试 testPreviewCanCancelOmniAndKeepTheStitchedSession，实际操作生成接片、打开订阅、取消、回到可导出状态。引擎 testTIFFCompressionOnPhotoExport、testLowBudgetPanoramaKeepsPlanAndCanRetryExport、testStandaloneLCCReviewsChosenFormatAndAppliesExactManualPreview 3/3 通过。未验证真机付费。回退应先处理 SUB-05 的保护提示及相关测试。

## SUB-05 关闭尚未导出的接片时先征求确认

依赖 SUB-03（2008c5d6）、SUB-04（b1777c07）。此前关窗直接销毁临时接片。Mac PanoramaWindowController 和 iPad MobilePanoramaWorkspace 在存在多帧结果时说明关闭需重拼，可继续编辑或明确放弃。Mac 后台任务成功入队和 iPad 保存完成后的自动退出不再询问。无新增检查点或高分辨率预览。中英文文案、双端 0.4.2（1）版本及对应 UI 测试同步。

本次 plutil 校验及 swift build -c release --product Photons -Xswiftc -enable-testing 成功。模拟器 xcodebuild test 的取消订阅后继续编辑和放弃接片 UI 流程、关闭后恢复视图及小图缩放测试 3/3 通过。Mac 仅编译，未手动点击。强制退出和进程终止不保留临时接片。回退需避免覆盖 TF043 的版本。

## TF043-TEST 用 Xcode 验证订阅交易和导出续接

依赖 SUB-01 至 SUB-05（1bf9767d）。将 Photons.storekit 只打入两个 iPad 测试包。使用美区目标测试价 Basic 月 19.99 / 年 167.99，Omni 月 34.99 / 年 293.99，其他地区拟按 Apple 建议价。Debug 单元测试宿主在 SKTestSession 启动前不先访问 StoreKit。UI 测试运行完整应用。无 Release 旁路。

本次 xcodebuild test（iPad Pro 11 M5，关闭并行测试）首次查询因宿主提前启动而无商品，终止了模拟器中挂起的测试应用。隔离宿主后验证了 4 个商品属于同一组、购买、强制续期、升级、恢复及退款。强制到期接口仍返回未来一年的有效交易，改为加速周期并关闭续费，验明已付期间仍可用、到期退回体验。storekit-3.log 中 testBasicPurchaseResumesOneStandardExport、testExportedPanoramaLocksOnlyTheTwoShiftFields 均通过，该次到期探针失败。修正后的 storekit-4.log 中 testPhotonsSubscriptions 和 testPreviewCanCancelOmniAndKeepTheStitchedSession 2/2 通过。未运行完整套件、真实商店跨设备、账单宽限和断网实机。回退本项需同步处理测试商品和测试宿主。

## TF043-BUILD 将 Mac 和 iPad 订阅测试版同步为 0.4.3（1）

依赖 TF043-TEST（40b402a3）。将 scripts/App-Info.plist 和 iPad 工程 Debug、Release 的 0.4.2 改为 0.4.3，构建号为 1。仅向 TestFlight 交付合并后的这一版。

本次 plutil -lint 通过，两个平台版本与构建号回读一致，python3 -m unittest discover -s scripts/tests -p test_testflight.py 10/10 通过。归档、上传和服务器状态后记。回退源码无法撤销上传。

## TF043-IPAD 核验并上传 iPad 0.4.3（1）

依赖 TF043-BUILD（ebf5e184）。xcodebuild archive 使用 Studio.xcconfig，禁用样片，确认只支持 iPad。归档为 .build/testflight-043-1/Photons-Studio-iPad-0.4.3-1.xcarchive，主程序 UUID 为 E22F43FA-2C51-32C2-A8DA-DF734BB7A24F。

本次 python3 local/testflight-043-1/verify.py ios local/testflight-043-1 校验通过。核对 com.leoaokma.photons、版本、Apple Distribution 签名、描述文件、dSYM 与 11 份镜头标定 SHA-256，确认无测试 RAW、.storekit 或 .xctest。沿用 local/testflight-035-26/ios-upload.plist 禁止自动改号，xcodebuild -exportArchive 于纽约时间 2026-12-13 12:53:46 返回 Upload succeeded 和 EXPORT SUCCEEDED。日志与校验结果在 local/testflight-043-1/ios-upload.log 和 ios-verified.json。Apple 端处理及测试组另记。回退本记录不会取消上传。

## TF043-MAC 核验并上传 Mac 0.4.3（1）

依赖 TF043-BUILD（ebf5e184）。swift build -c release 成功，archive-mac.py 经 scripts/testflight.py 打包。沙盒全景 worker 检查通过，四个辅助程序均有匹配的 dSYM。归档为 .build/testflight-043-1/Photons-Studio-Mac-0.4.3-1.xcarchive，主程序 UUID 为 854AACE5-4669-37A2-B3A0-D5BE49FF8AB3。

本次 python3 local/testflight-043-1/verify.py macos local/testflight-043-1 校验通过。核对 com.leoaokma.photons、版本、Apple Distribution 签名、描述文件、dSYM 与 11 份镜头标定 SHA-256，确认无测试 RAW、.storekit 或 .xctest。沿用 local/testflight-035-26/macos-upload.plist 禁止自动改号，xcodebuild -exportArchive 于纽约时间 2026-12-13 12:54:01 返回 Upload succeeded 和 EXPORT SUCCEEDED。日志与校验结果在 local/testflight-043-1/macos-upload.log 和 macos-verified.json。Apple 端处理及测试组另记。回退本记录不会取消上传。

## TF043-STORE 配置 Apple 订阅组并按最终定价校准测试样本

依赖 SUB-01、TF043-TEST（40b402a3）。原后台没有订阅组。在 App Store Connect 创建 Photons Studio 组 22701440 及四个自动续期订阅，设置英语（美国）和简体中文名称及描述。仅锚定美元，现有 175 个商店按 Apple 建议价，未自动加入未来新增商店。年付一次扣清，未启用 12 个月分期。Apple 没有 293.99 美元档，按用户选择使用 289.99。同步 Tests/StoreKit/Photons.storekit，不改变已上传的二进制。

本次重新加载后台确认两个 Omni 都为第 1 级，两个 Basic 都为第 2 级。商品均为 Prepare for Submission，未提交正式审核。核对四个本地商品及价格，xcodebuild test 复跑 IPadEngineTests/testPhotonsSubscriptions 通过。未在真实 TestFlight 账号验证远程商品或同步延迟。回退测试文件不会改动后台商品和价格。

[订阅组](https://appstoreconnect.apple.com/apps/6835570029/distribution/subscription-groups/22701440) 的定价记录如下，中国大陆仅展示 Apple 当时生成的价格。

|套餐|Apple 商品编号|美元|人民币|
|---|---|---:|---:|
|Omni 月|6846804343|34.99|228|
|Omni 年|6846817220|289.99|1998|
|Basic 月|6846814681|19.99|148|
|Basic 年|6846817961|167.99|1198|

## TF043-VERIFY 确认两端 TestFlight 分发并记录沙盒协议阻塞

依赖上传 TF043-IPAD（f36e4273）、TF043-MAC（b364703f）和订阅配置 TF043-STORE（caf3fa1c）。2026-12-13 在内置浏览器确认双端上传处理为 Complete。分别保存中英双语 What to Test 并重载核对，勾选 Developer Beta 和 Private Beta，保留自动通知，仅提交 Beta App Review。构建详情均为 Groups (2)。按平台和构建链接回读两组列表，内测 Testing、外测 Waiting for Review。未验证个人设备安装和实际接收通知。没有提交正式上架。

核查 Business 发现 Paid Apps Agreement 为 New，提示先更新法律实体资料。Apple 要求 Active 才能在沙盒测试内购。当前不能验证远程购买、恢复和跨设备同步，免费体验和取消可先测，未取得有效订阅不能导出照片。未代签或变更法律、税务和银行信息。回退本记录不会改变分组、审核或协议状态。

|构建|[Developer Beta](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/80db453c-65e8-44c3-a63e-7a1e5f461aa9/builds)|[Private Beta](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/f5df1ef4-8e90-459a-9fb3-8b23a2f39624/builds)|
|---|---|---|
|[Mac 0.4.3（1）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/ea8155e6-3d31-4008-b55c-e72940ee3f1f)|Testing|Waiting for Review|
|[iPad 0.4.3（1）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/ios/be7f3c6f-0d82-4e66-8233-4b38eb2436b4)|Testing|Waiting for Review|

[Apple 的内购配置说明](https://developer.apple.com/help/app-store-connect/configure-in-app-purchase-settings/overview-for-configuring-in-app-purchases/)列出了付费协议生效要求及商品元数据同步时间。协议在 [App Store Connect 商务页](https://appstoreconnect.apple.com/business) 由账户持有人处理。生效后应在两端分别验证加载本地价格、Basic 普通导出、升级 Omni 导出接片、跨设备恢复、离线重开和到期收回。TF043-VERIFY 自身提交用 `git log -1 --grep='^TF043-VERIFY '` 查询。
