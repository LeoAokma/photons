# Photons Studio 0.4.0（1）TestFlight

起点为 `95e87df5`，包含 [照片拖放与性能审查](drop-performance-20261213.md) 和 [DNG 与 LCC](dng-lcc-20261213.md) 的本地提交。未引入外部代码、PR 或 issue。

|追踪编号|验收|依赖|
|---|---|---|
|TF0401-VERSION|两端版本 0.4.0、构建号 1|上述源码|
|TF0401-LOCAL|编译并打开 Mac 本地版|VERSION|
|TF0401-MAC|签名、核验和上传 Mac 归档|VERSION、LOCAL|
|TF0401-IPAD|签名、核验和上传 iPad 归档|VERSION，上传在 LOCAL 之后|
|TF0401-VERIFY|核对两端服务器状态|MAC、IPAD|

## TF0401-VERSION

Mac 的 `scripts/App-Info.plist` 和 iPad app 的 Debug、Release target 从 0.3.6（3）同步调整到 0.4.0（1）。`plutil -lint` 两个文件均通过，回读确认版本和构建号。`python3 -m unittest discover -s scripts/tests -p 'test_testflight.py'` 10 通过。此项仅更新版本，签名与上传另记。回退源代码不能撤销已交付的 Apple 构建。

## TF0401-LOCAL

依赖 TF0401-VERSION `57b571b8`。在当前工作区对主工程、Vendor/hdrmerge-swift 和 Vendor/ansel-denoise-swift 分别运行 `swift build -c release`，三次均成功。通过 `PHOTONS_APP` 指向独立本地路径执行 `scripts/bundle-app.sh release`，保留原有本地应用和系统 TestFlight 安装。没有强制退出旧进程。

`~/Applications/Photons Studio 0.4.0 (1) Local.app` 经 codesign --verify --deep --strict、Info.plist 和 11 份标定的 SHA-256 对照通过。已从该路径打开，主窗口显示源码标记 `57b571b`，运行进程路径一致。此为本地开发签名，仅验证启动。分发包另作签名。

## TF0401-IPAD · iPad 上传

依赖 TF0401-VERSION（`57b571b8`）和 TF0401-LOCAL（`ac6deedd`）。用 `xcodebuild archive` 对 Photons iPad Preview 进行 Release 真机归档，使用 Studio.xcconfig 和手动分发签名，关闭样片资源。设备系列仅 iPad，最低系统 iPadOS 18.0，未携带 dnglab。 归档保留在 `.build/testflight-040-1/Photons-Studio-iPad-0.4.0-1.xcarchive`。主程序 UUID 为 `0D0B63CB-FC70-3454-BF9C-9A50BE5A1AF9`。

`python3 local/testflight-040-1/verify.py ios local/testflight-040-1` 验证通过。分发标识符为 `com.leoaokma.photons`，版本为 0.4.0（1）。Apple Distribution 签名、描述文件、主程序 dSYM 和 11 份白板标定的 SHA-256 均符合预期，未发现测试原片。

纽约时间 2026-12-13 01:54:21，`xcodebuild -exportArchive` 返回 `Upload succeeded` 与 `EXPORT SUCCEEDED`。沿用 `local/testflight-035-26/ios-upload.plist`，关闭自动改号。回执见 `local/testflight-040-1/ios-upload.log`。Apple 已接收，后续处理另行核对。没有从 TestFlight 安装或调整测试组。回退本记录不会撤回上传。

## TF0401-MAC · Mac 上传

依赖 TF0401-VERSION（`57b571b8`）和 TF0401-LOCAL（`ac6deedd`）。使用 `scripts/testflight.py` 和本地 archive-mac.py 生成分发包。分发版标记 `ac6deed`，已核对与 `57b571b8` 之间仅有报告变化。沙盒中的全景 worker 运行成功，四个辅助可执行文件均有匹配的 dSYM。 归档保留在 `.build/testflight-040-1/Photons-Studio-Mac-0.4.0-1.xcarchive`。主程序 UUID 为 `B624C7DB-09DA-3253-A98C-B81574161CEF`。

`python3 local/testflight-040-1/verify.py macos local/testflight-040-1` 验证通过。分发标识符为 `com.leoaokma.photons`，版本为 0.4.0（1）。Apple Distribution 签名、描述文件、主程序 dSYM 和 11 份白板标定的 SHA-256 均符合预期，未发现测试原片。

纽约时间 2026-12-13 01:54:25，`xcodebuild -exportArchive` 返回 `Upload succeeded` 与 `EXPORT SUCCEEDED`。沿用 `local/testflight-035-26/macos-upload.plist`，关闭自动改号。回执见 `local/testflight-040-1/macos-upload.log`。Apple 已接收，后续处理另行核对。没有从 TestFlight 安装或调整测试组。回退本记录不会撤回上传。

## TF0401-VERIFY · App Store Connect 核验

2026-12-13 纽约时间 01:58，在内置浏览器中核对了 Photons Studio 的 macOS 和 iOS 两个版本列表及各自的构建详情。两个平台的 Build Uploads 均由 Processing 变为 Complete，创建时间均为 01:54。下表链接均已打开并确认标题为 0.4.0 (1)。

|平台与构建|上传处理|TestFlight 状态|已关联测试组|
|---|---|---|---|
|[Mac 0.4.0（1）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/040ceceb-1bbf-447c-ba33-a7f98dab38a0)|Complete|Ready to Submit|0|
|[iPad 0.4.0（1）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/ios/e67ad475-c768-4e1b-b838-4c11343e35a8)|Complete|Ready to Submit|0|

两端签名包通过 Xcode 并行上传，内置浏览器用于核验。交叉检查两份归档，确认 11 个标定文件的摘要一致。未更改测试说明、添加测试组、通知测试者或提交 Beta App Review。尚未从 TestFlight 安装，无 iPad 真机运行结果。Git 回退只影响本地记录和版本设置。

|编号|本地提交|用途|
|---|---|---|
|TF0401-VERSION|`57b571b8`|同步版本|
|TF0401-LOCAL|`ac6deedd`|编译及启动记录|
|TF0401-IPAD|`e02a8f57`|iPad 上传回执|
|TF0401-MAC|`b4284cba`|Mac 上传回执|
|TF0401-VERIFY|`git log -1 --grep='^TF0401-VERIFY '`|双平台处理结果和链接|

对 `95e87df5..HEAD` 执行 `git diff --check` 通过。版本设置提交后，跟踪的文件仅有本报告发生变化。没有推送分支。
