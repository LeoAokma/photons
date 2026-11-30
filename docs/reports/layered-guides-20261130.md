# Photons 分层首次使用教程

| 编号 | 可验收行为 | 依赖 | 本地提交 |
| --- | --- | --- | --- |
| GUIDE-01 | 初始教程区分打开图库、查看单张、导入原片及导出成片 | 已有 Mac/iPad 教程 | `cacee49f` |
| GUIDE-02 | 基础教程结束打开真实设置，展示入口、快捷键和各标签 | 01 | `0b3157be` |
| GUIDE-03 | 选择接片模式、编辑、导出分别展示首次教程 | 02 的分层引导控件 | `13a87547` |
| GUIDE-04 | 独立 LCC 的实拍平场、镜头配置各有首次教程 | 02 的分层引导控件 | `a739063b` |
| GUIDE-05 | 本地 Mac 安装及原图库启动复核 | 01–04 | 本报告的交付提交，见下方检索命令 |

## GUIDE-01 · 打开、导入和导出

Mac 打开既有 .photonslibrary 图库，导入只索引原片，导出渲染图像文件。iPad 自动使用本机图库，导入复制照片，双击查看单张，导出成片。更新首次教程的英、简中文案，在 iPad 的首次流程增加导出步骤。通过与 Open、ImportPanel 和 iPad 文件选择入口对照，以及解析两份 JSON、对照导出步骤与 UI 回归的预期顺序进行验证。此提交未更改文件操作。应用编译和端到端导航在后续提交复核。

## GUIDE-02 · 打开设置并逐页引导

依赖 GUIDE-01（`cacee49f`）。完成最后一页会在真实设置窗口或设置页继续，提前关闭会返回工作区。Mac 介绍应用菜单、⌘,、常规下的三个标签及其余六页；iPad 介绍顶部齿轮、外接键盘 ⌃, 和三个设置标签。逐步切换当前页面，教程只浏览设置。复用原 iPad 高亮、手势和定位控件至 PhotonsWorkspaceUI。验证 Mac 的 WorkspaceGuideTests、iPad 导航及 Quick Start 首次启动/帮助重播 UI 用例。未在实体 iPad 测试。

## GUIDE-03 · 接片三层引导

依赖 GUIDE-02（`0b3157be`）。Mac 和 iPad 均分开记录模式选择、移轴编辑、透视编辑和接片导出的首次引导。每层的高亮指向实际控件；可关闭或重播。沿用 iPad 编辑界面原有的细分教程，只在首次进入时自动打开。接片导出的步骤覆盖输出格式、尺寸及保存；普通照片导出不触发接片引导。工具的完成记录独立于图库和 build，关闭某层不影响其他层。涉及两端接片和导出视图、共享教程状态、双语文案与回归。无上游移植。

验证：Mac 的 WorkspaceGuideTests 与 ExportSheetPresentationTests 共 4 项通过。iPad 的 testAllGuidesSupportSwipingWithoutChangingPhotosOrPanorama 逐层打开选择模式、移轴编辑和导出教程，检查滑动和返回、关闭后的重播，并关闭再打开导出面板确认该层不会自动重复。回退 LCC 教程前需保留本项共享的首次访问记录及滚动定位。

## GUIDE-04 · LCC 的两种校正方法

依赖 GUIDE-03 的首次访问记录和回看按钮（`13a87547`）。Mac 和 iPad 的独立 LCC 均为「实拍平场」与「镜头配置」分别记忆首次访问。Mac 先检查所选文件的全景清单或原始像素几何，再为实际显示的标签启动教程。两种方法可分别关闭和重播。实拍平场说明同一后背、镜头、光圈和移轴的要求，并结合各平台实际的配对及校正入口。镜头配置说明画幅、解算、预览对照、手动对齐及确认。引导翻页只显示控件，不运行校正或写入标注。

改动涉及 PhotonsWorkspaceUI 的 ToolTutorial、Mac 的 LCCWindowController、iPad 的 MobileLCCSheet、双语文案和导航测试。iPad 模拟器的 testStandaloneLCCTutorialsFollowTheSelectedMethod 逐页验证了两种方法、切换标签、避免重复触发和手动重播。实体 iPad 未测试。本项为本地实现，未移植上游代码；可单独回退。

Mac 运行 `swift test --filter 'WorkspaceGuideTests|StandaloneLCCPreviewTests'`。给定实拍 B0000604.3FR 后，3 项教程回归与 2 项真实像素回归全部通过，涵盖手动应用最后一次预览和切换方法后的校正对照。首次未指定样片的运行跳过了后两项。

## GUIDE-05 · 本地交付及平台复核

从干净的 GUIDE-04（`a739063b`）构建 `0.3.5 (23)`。Mac 通过 `swift build -c release` 和 `codesign --verify --deep --strict`。逐字节比对七份镜头配置和中英文资源。另用实拍 B0000604.3FR 运行 Release 的 WorkspaceGuideTests 和 StandaloneLCCPreviewTests，五项全部通过。

iPad 模拟器分别通过启动后进入真实设置及帮助重播、接片三个窗口的首次引导、独立 LCC 两个标签和重播。iPadOS arm64 真机目标也已通过 `xcodebuild -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`，核对产物中英两份翻译均与源码一致。该次真机目标验证为编译验证，未安装到实体设备，本次未上传 TestFlight。

已从原安装位置打开 `~/Applications/Photons Studio.app`，使用原有 `local/Panorama-Demo.photonslibrary`。通过进程参数、窗口标题和辅助功能中的「下一步」按钮确认新版本停在首屏，未代替用户翻页。切换前后只读核对有效照片数 277、拍摄标注 276 条的所有列以及数据库版本 10。确认旧进程退出、目录内只有旧应用后，将 build 22 移到 `~/.Trash/studio-035-22-lcc-travel`。build 23 的本地输出目录指向已安装的这一份应用。

本交付提交只记录安装及验证，应用源码为前四项。可用 `git log -1 --format=%h --grep='Verify local build 23'` 查找该提交。所有提交均保存在本地分支。
