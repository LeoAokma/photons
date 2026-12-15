# Photons Studio 0.4.4（1）Mac 本地构建与旧版清理

2026-12-15 按用户要求在 Mac 编译并打开本地最新版，确认启动后再清理无关旧构建。两步独立记录，未引入外部代码。提交列中的 Git 标题前缀可用 `git log --oneline -- docs/reports/local-044-1.md` 查询。

|编号及提交标题前缀|验收目标|依赖|
|---|---|---|
|LOCAL044-MAC|从当前源码重新编译和启动 Mac 本地版|23f14353|
|LOCAL044-CLEAN|回收旧版、清理重复的发布工作副本和测试构建|LOCAL044-MAC|

## LOCAL044-MAC 本地编译与启动

用户应用程序目录中的开发版是 0.4.0（2）。本次从干净的 `23f14353` 编译 0.4.4（1），与 [TestFlight 构建](testflight-044-1.md) 的版本提交 `c4b4470e` 之间仅有报告差异。在主工程和 Vendor 下的 ansel-denoise-swift、hdrmerge-swift 分别执行 `swift build -c release --disable-automatic-resolution`，均成功。日志含已有的 Swift 警告。调用 `scripts/bundle-app.sh release` 重新打包，保留本地标识符 `com.nousresearch.photons`。沿用本轮开放测试的导出设置，仅在暂存的本机应用中经 `scripts/testflight.py` 的版本检查写入 `PhotonsOpenTestFlight=0.4.4-1`，然后本地 ad hoc 签名。

安装在 `~/Applications/Photons Studio 0.4.4 (1) Local.app`。在安装前后均核对了 Info.plist 中的 0.4.4（1）、23f1435 和测试标记，主程序与本次 Release 的 UUID 一致（00549AAE-CD4B-3417-8F4E-AC0B025DC838）。`codesign --verify --deep --strict`、4 个独立可执行文件的签名及 11 份内置标定与源码 SHA-256 对照均通过。用 `open` 启动，NSWorkspace 与 CGWindowList 实测该路径已完成启动、处于前台、有一个可见窗口。构建日志保存在本机 `local/mac-local-044-1.LadBCk/`。

本次仅在 Mac 验证打包、签名和启动，未做照片导出、交易或 iPad 测试。该包供本机测试，未上传。旧版回收前可退出新版并打开 0.4.0（2）。Git 记录的回退不会卸载应用。
