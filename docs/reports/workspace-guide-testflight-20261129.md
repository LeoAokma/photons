# Photons Studio 0.3.5（14）首次教程与双平台 TestFlight

| 追踪项 | 验收 | 依赖 |
| --- | --- | --- |
| MAC-TOUR | 首次正常启动按本构建展示可前进、返回、跳过的桌面高亮教程 | 既有工作区 |
| MAC-HELP | 从 Mac 设置／帮助菜单重新进入教程 | MAC-TOUR |
| IPAD-HELP | iPad 设置也可直接重看首启教程 | 既有 iPad 教程 |
| TF-MAC、TF-IPAD | 各自签名归档、核验、上传 0.3.5（14） | 上述功能 |
| TF-GROUPS | 核对 Developer Beta 与 Private Beta 的两个平台版本 | Apple 处理完成 |

## MAC-TOUR

Mac 工作区以本构建独立记录「跳过／完成」。正常启动时在原窗口内指向真实的打开、导入、视图切换、检查器、全景选片区域及导出控件。尚未创建图库也能阅读。关闭程序但未结束教程，下次还可看到。启动遇到图库权限提示时等待原对话框结束。使用 AppKit、动态外观、双语资源及键盘 ← / → / ↩ / Esc，沿用 iPad 按构建记录的交互习惯。

范围为 PhotonsApp、EditorWindowController、WorkspaceRootView、WorkspaceGuide 和本地化。没有数据迁移。Mac Release 构建成功；WorkspaceGuideTests 实际验证六个目标、前进返回、完成与按构建区分。另在真实编辑器窗口遍历六步检验卡片和文字都在可见范围，检查中文截图，最终两项验收通过，未出现布局约束冲突。未用实体 VoiceOver 完成听读。

## MAC-HELP

依赖 MAC-TOUR `04c01090`。Mac 的「设置 → 帮助」和系统菜单栏「帮助」均提供「重新查看入门教程」。重播会收起设置并返回编辑窗口；教程已经打开时回到第一步，遇到系统对话框则等待它关闭。改动涉及 SettingsWindowController、AppMenu、工作区教程及双语资源。Release PhotonsUI 构建成功，AppKit XCTest 验证菜单实际分派、设置收起、在当前窗口从头重播、六步导航及布局。实体 VoiceOver 未单独验证。

## IPAD-HELP

依赖 MAC-HELP `59034216` 的共用中英文文案，沿用 iPad 已有的入门教程。设置的常规页新增「帮助 → 重新查看入门教程」，回到工作区后从欢迎页开始。工具栏问号仍提供针对当前视图的指引。范围为 MobileSettingsWorkspace、MobileSettingsView、MobileWorkspaceView 及 IPadUITests。iPad Pro 模拟器实际运行 `testQuickStartAppearsOnceForEachBuildAndHelpCanReplay`；覆盖首启、同一构建重开、问号、设置重播及新构建首启，1 项通过。未在实体 iPad 上安装。

## TF-IPAD

功能源码为 IPAD-HELP `c6e12a1a`，包含 MAC-TOUR、MAC-HELP 以及上一轮全景及 RAW 改动。使用 Studio.xcconfig 手动分发签名，iPadOS Release 归档（仅 iPad、最低 iPadOS 18）。`verify.py ios` 核实包名、版本 0.3.5（14）、分发描述文件、严格签名、dSYM UUID 以及七份内置 .photonslcc 的 SHA-256，归档未包含样片 RAW。使用 `xcodebuild -exportArchive` 上传；纽约时间 2026-11-29 01:22:57，Xcode 返回 `Upload succeeded` 和 `EXPORT SUCCEEDED`。未使用实体 iPad 安装测试。Apple 的测试组分配另见 TF-GROUPS，回退代码不会撤销上传。

## TF-MAC

由同一功能提交 `c6e12a1a` 构建 Release、签名并归档。通过严格签名校验、分发描述文件、主程序及三个辅助程序的 dSYM UUID、沙盒内接片工作进程实测、七份镜头配置的 SHA-256 及无样片 RAW 检查。`xcodebuild -exportArchive` 在纽约时间 2026-11-29 01:24:08 返回 `Upload succeeded` 和 `EXPORT SUCCEEDED`。iPad 上传记录见 `e6edc6a4`。同源码的本地 Mac 应用已启动；独立复制上轮接片测试图库，用 SQLite 在线备份生成副本。实际窗口通过辅助功能读到了跳过、上一步和下一步。此项没有从 TestFlight 另行下载安装；服务端分组状态见下节。

## TF-GROUPS

在 Codex 内置浏览器打开 App Store Connect 的两个构建详情，为每个平台保存对应的中英文测试说明，选择 Developer Beta 与 Private Beta 并提交外测审核。提交后回读每个构建的两条组关联，并独立刷新两个组的 Builds 清单，按平台核对同一版本 0.3.5（14）的结果。

| 构建 | Developer Beta（内测） | Private Beta（外测） |
| --- | --- | --- |
| [macOS build 14](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/9040bdb0-4ea4-4cd5-8127-111d8cdfc31d) | Testing | Waiting for Review |
| [iPad build 14](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/ios/24785ca5-ec27-4936-8d96-72d0a010fcdf) | Testing | Testing |

状态以 2026-11-29 提交后的回读为准。Mac 外测由 Apple 审核，已启用获批自动通知。核对时 Private Beta 有 0 名现有测试者。[Developer Beta 构建](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/80db453c-65e8-44c3-a63e-7a1e5f461aa9/builds) · [Private Beta 构建](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/f5df1ef4-8e90-459a-9fb3-8b23a2f39624/builds)

| 追踪编号 | Git 提交 |
| --- | --- |
| MAC-TOUR | `04c01090` |
| MAC-HELP | `59034216` |
| IPAD-HELP | `c6e12a1a` |
| TF-IPAD | `e6edc6a4` |
| TF-MAC | `bf8ee2d4` |
| TF-GROUPS | 本节所在提交，可用 `git log -1 --grep='^TF-GROUPS:'` 定位 |
