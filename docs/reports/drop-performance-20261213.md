# 照片拖放与性能审查 · 2026-12-13

起点为 `6eb15a07`，在 `codex/036-iq4-lcc-panorama` 分支工作。以下各节的编号对应提交标题开头，可用 `git log -1 --grep='^DROP-MAC '` 等命令定位。代码均为本次实现，无移植来源。测试结果仅指本轮执行。

## 范围与依赖

- DROP-MAC 和 DROP-IPAD 分别负责两个工作区的拖放入口。Mac 按原位置引用，iPad 复制到本机图库。
- PERF-IMPORT 检查导入时的查重和授权，PERF-EXPORT 检查普通及 HDR 导出，PERF-CACHE 检查缓存命中和写入。各自按可独立回退的行为细分。均可在原导入、导出和缓存流程上验证。
- PERF-AUDIT 汇总上述验证、实际改动及尚未改动的候选项。计时区分单个步骤和完整工作流。

## DROP-MAC · 访达照片导入

主窗口的 `WorkspaceRootView` 接收本地文件 URL，按图库支持的扩展名和普通文件类型筛选，去掉重复路径。不扫描拖入的目录，导入文件夹仍走 ⇧⌘I。未打开图库时先选库，已在导入或有工作区引导、模态面板时不接收新批次。沿用最近的去重选择、文件授权、后台导入、取消、首张选中与预览准备。菜单仍显示原面板。同步更新中英文引导、README、导入注释和 `ImportUITests`。可独立回退。

本次以 `PHOTONS_LANGUAGE=zh-Hans swift test --filter 'ImportUITests|ImportRootSelectionTests|IndependentImportTests|SourceAccessTests|FileAccessTests'` 运行 32 项，全部通过。初次 Release 编译过程中增加了同一路径重复拖入用例，较早编译的窗口代码仍处理三次并触发失败提示。加入路径去重后重新构建的 Debug 通过。覆盖实际 AppKit 拖板、临时图库和 JPEG。尚未手动跨窗口拖动、签名沙盒或外置卷验证。
