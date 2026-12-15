# Photons Studio 0.4.4（1）Mac 本地构建与旧版清理

2026-12-15 按用户要求在 Mac 编译并打开本地最新版，确认启动后再清理无关旧构建。两步独立记录，未引入外部代码。提交列中的 Git 标题前缀可用 `git log --oneline -- docs/reports/local-044-1.md` 查询。

|编号及提交标题前缀|验收目标|依赖|
|---|---|---|
|LOCAL044-MAC `f7b042e7`|从当前源码重新编译和启动 Mac 本地版|23f14353|
|LOCAL044-CLEAN|回收旧版、清理重复的发布工作副本和测试构建|LOCAL044-MAC|

## LOCAL044-MAC 本地编译与启动

用户应用程序目录中的开发版是 0.4.0（2）。本次从干净的 `23f14353` 编译 0.4.4（1），与 [TestFlight 构建](testflight-044-1.md) 的版本提交 `c4b4470e` 之间仅有报告差异。在主工程和 Vendor 下的 ansel-denoise-swift、hdrmerge-swift 分别执行 `swift build -c release --disable-automatic-resolution`，均成功。日志含已有的 Swift 警告。调用 `scripts/bundle-app.sh release` 重新打包，保留本地标识符 `com.nousresearch.photons`。沿用本轮开放测试的导出设置，仅在暂存的本机应用中经 `scripts/testflight.py` 的版本检查写入 `PhotonsOpenTestFlight=0.4.4-1`，然后本地 ad hoc 签名。

安装在 `~/Applications/Photons Studio 0.4.4 (1) Local.app`。在安装前后均核对了 Info.plist 中的 0.4.4（1）、23f1435 和测试标记，主程序与本次 Release 的 UUID 一致（00549AAE-CD4B-3417-8F4E-AC0B025DC838）。`codesign --verify --deep --strict`、4 个独立可执行文件的签名及 11 份内置标定与源码 SHA-256 对照均通过。用 `open` 启动，NSWorkspace 与 CGWindowList 实测该路径已完成启动、处于前台、有一个可见窗口。构建日志保存在本机 `local/mac-local-044-1.LadBCk/`。

本次仅在 Mac 验证打包、签名和启动，未做照片导出、交易或 iPad 测试。该包供本机测试，未上传。旧版回收前可退出新版并打开 0.4.0（2）。Git 记录的回退不会卸载应用。

## LOCAL044-CLEAN 清理旧本地应用及构建副本

依赖 LOCAL044-MAC（`f7b042e7`）。先用 `git worktree list`、`git rev-list` 和 `git status` 检查 9 个工作区，其他工作区无独有提交，保留 Deghost 原有 Package.resolved 修改。核对旧应用签名、版本与源码祖先关系，确认无占用。用 FileManager.trashItem 回收 0.4.0（2）Local（`c2e4c0e`）与 IQ4 Beta 0.3.5（3）（`c1a49cc`），回读两份 Info.plist 均与回收前一致。可从废纸篓恢复。IQ4 原始分发 ZIP 留在 `local/out/iq4-mac-beta-c1a49cc7/`，校验值与原报告一致。

在当前工作区核对 `git ls-files`、`git check-ignore`、`lsof`、逐文件 SHA-256 及符号链接。清理 0.3.5 至 0.4.3 的 4 份重复应用与 9 组重复 dSYM，完整副本随相应版本的 Mac .xcarchive 保存在 `.build/testflight-*/`。另清理 `.build/out/Products/` 的 8 个 Debug 与 1 个 Release XCTest 产物，可按需重新编译。另两份内含调试符号的旧测试包保留。

本次复查 22 个原路径均已移除，归档内对应副本摘要一致，盘点的 25 份 xcarchive 与 8 个 pkg 均在。清理目标合计 3,889,436 KiB，文件系统即时可用空间增加 1,909,202,944 字节，未计入废纸篓。清理后新版签名、运行路径及可见窗口复查通过。保留系统 TestFlight 安装与授权管理工具。没有重新运行测试或验证归档安装。Git 回退仅影响记录。

本机 `local/mac-local-044-1.LadBCk/` 中的 `trash.log`、`cleaned.jsonl`、`archives.json`、`space.json` 保存回收、对应归档位置、摘要和容量记录。可用 `git log -1 --oneline --grep='^LOCAL044-CLEAN '` 定位此项提交。
