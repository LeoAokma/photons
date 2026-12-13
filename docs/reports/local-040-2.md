# Photons Studio 0.4.0（2）本地替换

源自 [Lightroom 迁移与合并](library-migration-20261213.md) 交付的 `4eb29f8c`。仅本机，不上传或推送。

|编号|验收|依赖|
|---|---|---|
|LOCAL0402-SPACE|先腾出构建必需空间|起点|
|LOCAL0402-VERSION|Mac、iPad 的构建号递增到 2|起点|
|LOCAL0402-MAC|生成并切换 Mac 本地 Release|SPACE、VERSION|
|LOCAL0402-CLEAN|回收旧本地版本并清理冗余产物|MAC|
|LOCAL0402-IPAD|iPad 本地构建检查及索引|VERSION、CLEAN|

## LOCAL0402-SPACE · 清理旧编译缓存，为本地构建预留空间

基于 4eb29f8c。构建前可用空间降至约 530 MiB。检查 9 个工作区，自当前分支看无独有提交，Deghost 的 Package.resolved 本地修改未动。只清理 .build/ipad、.build/ipad-release 的普通 Build/Intermediates.noindex 和前者的索引、模块与编译缓存。

本次验证用 `git worktree list`、`git rev-list`、`git status`、`git ls-files`、`ps`、`lsof` 及目录逐个核查。未发现受跟踪文件、在用进程、近一小时写入、发布包或原片。删除后检查 7 个目标均已不存在，du 合计 1072 MiB，df 当时显示可用 1.6 GiB。清单在本机 local/local-040-2/space.json。

没有改动代码，未在此步编译。回退报告不能恢复生成缓存，后续构建会按需生成。保留全部工作区、源文件、依赖、ArchiveIntermediates、归档、符号和发布记录。

## LOCAL0402-VERSION · 将本地 Mac 和 iPad 构建号同步为 0.4.0（2）

依赖 4eb29f8c 的照片库迁移和合并版本。沿用双端同步设置，Mac 的 CFBundleVersion 及 iPad Debug、Release 的 CURRENT_PROJECT_VERSION 从 1 升至 2，市场版本保留 0.4.0。

本次验证用 `plutil -lint` 检查两个工程设置均通过，回读确认版本及构建号，`python3 -m unittest discover -s scripts/tests -p test_testflight.py` 10 项通过。

本步只改默认版本，未进行分发。回退时两端应一起恢复，不会改动 Apple 端已上传的 build 1。

## LOCAL0402-MAC · 切换到含 Lightroom 迁移与合并菜单的 Mac 本地 Release

依赖 LOCAL0402-SPACE 和 LOCAL0402-VERSION。旧本地 build 1 仍在运行。在干净的 c2e4c0e1 上生成 0.4.0（2），暂存包验证通过后安装到 `~/Applications/Photons Studio 0.4.0 (2) Local.app`。确认旧版无任务在运行后正常退出并启动新版。

本次验证用 `swift build -c release --disable-automatic-resolution` 和 `scripts/bundle-app.sh release` 构建成功。`codesign --verify --deep --strict`、版本及源码标识、11 份镜头配置散列、4 个辅助程序和中英文各 60 个迁移键均通过。`ps` 确认仅新版本在运行，窗口显示 c2e4c0e，原照片库自动重开在全部照片。实际展开文件菜单，确认从其他软件迁移照片库 → Lightroom 及合并照片库可见。

本步只进行启动和入口验证，未在当前库执行导入或合并，未重新运行全部单测。保留系统目录 TestFlight 版。回退可以关闭新版并切回保存的 build 1，Git 回退仅影响记录。

## LOCAL0402-CLEAN · 将四份旧本地应用移入废纸篓并清理重复的测试产物

依赖 LOCAL0402-MAC（12b88e90）。移入废纸篓的应用包括 ~/Applications 中的 0.3.6（3）、0.4.0（1）和两份迁移测试包（local/lib-migration 与 .build/lib-migration-first.bnWf92），分别对应 576a8d3、57b571b、4eb29f8、3759656-dirty。清理空暂存目录与 .build/out/Products/Release 中上次构建生成的 8 个 Photons 测试包。

本次验证用 `codesign --verify --deep --strict`、Info.plist、`git merge-base`、`git diff 37596562 4eb29f8c -- Sources scripts`、`ps`、`lsof`、`file` 及目录清单核实来源与空闲状态。FileManager.trashItem 返回的四个路径均能回读原版本，四处原路径已不存在。8 个测试包已移除，du 合计 1559 MiB，连同 SPACE 共约 2.57 GiB 可再生成文件，未把废纸篓计入。再次核实 build 2 的进程和签名、两端旧归档、系统应用与独立迁移测试库均在。

本机 local/local-040-2/trash.log 和 cleanup.json 记录路径。废纸篓未清空，可从中恢复旧应用。测试包下次构建测试时重建，未运行已删除的旧测试包。含 dSYM 的旧产物、用户照片、照片库、发布归档及工作区均保留。Git 回退不会移动本机文件。

## 提交索引

|追踪编号|本地提交|内容|
|---|---|---|
|LOCAL0402-SPACE|`fe684e72`|清理旧编译缓存|
|LOCAL0402-VERSION|`c2e4c0e1`|同步构建号，也是 Mac 包的源码版本|
|LOCAL0402-MAC|`12b88e90`|Mac 安装和启动验证|
|LOCAL0402-CLEAN|`9725bdc6`|旧包回收及清理，也是 iPad 归档的源码版本|
|LOCAL0402-IPAD|本节所在提交，可用 `git log -1 --grep='^LOCAL0402-IPAD '` 定位|iPad 签名归档和最终验证|
## LOCAL0402-IPAD · 完成 iPad 0.4.0（2）本地签名归档并验证独立性

依赖 LOCAL0402-VERSION 与 LOCAL0402-CLEAN。在 9725bdc6 构建 iPad Release，与 Mac 使用相同源码和版本配置，期间仅报告有差异。产物为 `.build/local-040-2/Photons-Studio-iPad-0.4.0-2.xcarchive`。沿用 `Apps/iPad/Studio.xcconfig` 和已有签名，禁用样片，不执行分发。

本次验证用 `xcodebuild archive`（Photons iPad Preview、Release、generic/platform=iOS）成功。用本机 `local/local-040-2/verify.py` 复核 Apple Distribution 签名、描述文件、版本、iPad 设备族、二进制与 dSYM 的 UUID、11 份配置的 SHA-256，确认无样片原始文件。确认本步单独生成的 DerivedData 内符号文件均与归档副本一致且没有进程占用，移除约 685 MiB 临时构建文件后再次独立验证归档通过。`git diff --check`、Mac 签名及进程路径复查通过。

未安装到实体 iPad，未做真机运行验证，未上传或推送。构建日志仍有未修改的源文件及 SwiftPM README 等警告。回退记录不会移除本地归档，build 1 发布归档保持原样。
