# MAC-IMPORT-01 · macOS 单张照片导入

内测用户在 build 26 报告桌面照片导入失败。随后在 macOS 27.2.1 上用 TestFlight 0.3.5（27，`c1a49cc7`）人工确认，桌面和 `Documents/Photos` 中的单张照片都可能失败，选择文件夹则成功。

## 原因与修改

系统文件面板授予了所选文件的访问权。导入协调器已经保存文件书签，图库随后又为父目录创建书签。沙盒拒绝后，导入可在创建导入记录前抛出 Cocoa 256。build 27 的 IIQ-04 仅为 IIQ 处理了这种授权。

MAC-IMPORT-01 让 macOS 引用导入使用已保存的单文件授权，所有支持的照片格式共用这个路径。图库继续按文件夹组织照片，用户随后选择整个目录时可补充目录授权。缺失扫描、完整性检查和延迟读取原片均按需恢复文件授权。改动涉及 PhotonsFileAccess、PhotonsCatalog 的 CatalogAPI、SourceAccess、Availability 及 ImportUITests。提交可用 `git log -1 --grep='^MAC-IMPORT-01 '` 定位。

## 本次验证

签名沙盒测试程序使用与 macOS 测试分发相同的三项文件访问 entitlement，在独立图库中调用实际导入服务。测试用 Foundation 书签向独立进程传递单张 JPEG 的授权，确认父目录书签返回 256，再分别运行 build 27 的图库代码和修复后的代码。

| 位置与操作 | Build 27 图库代码 | 修复后 |
| --- | --- | --- |
| 桌面子文件夹，只授权一张 JPEG | 导入抛出 Cocoa 256，库中原有的 1 条记录仍在 | 成功新增 1 张，新进程重开后能解码新旧两张 |
| `Documents/Photos` 子文件夹，只授权一张 JPEG | 同样返回 256，原有记录仍在 | 成功新增 1 张，新进程重开后能解码新旧两张 |
| 随后选择 `Documents/Photos` 下的整个测试文件夹 | 单张失败后整夹导入成功，新增 JPEG 和 PNG | 保留已导入的 JPEG，仅新增 PNG |
| 整夹导入后退出并重开 | 文稿测试图库 3 张均可解码，缺失 0、离线来源 0 | 桌面和文稿测试图库各有 3 张可解码照片，缺失 0、离线来源 0 |

Release 构建完成。设置中文界面、真实 IQ4 样片和独立运行的 dnglab 后，以下命令运行 42 项，全部通过，无跳过。

```sh
swift test -c release --skip-build --filter 'ImportUITests|ImportRootSelectionTests|IndependentImportTests|SourceAccessTests|FileAccessTests|IQ4LibraryTests|MissingFilesTests'
```

新增回归通过 GUI 导入协调器导入单张 JPEG，检查同目录其他照片没有入库，重开库后按文件书签读取改名的原片，再选择整个目录时保留已有记录并补入另一张。首次未提供样片时 IQ4 测试跳过，一次误用分发包内继承沙盒的 helper 时解包失败，最终验证使用独立测试 helper 完成。

## 范围与回退

本次验证覆盖本机文件、独立签名沙盒和 GUI 导入协调器。修复版尚未通过 TestFlight 分发，外置卷与 iCloud 占位文件未实测。复现中已有记录保留，最初用户反馈的旧照片从界面消失仍缺少该机的复现证据。本改动沿用 IIQ-04 的文件授权机制，无数据库迁移，可独立回退；回退后普通照片将失去按单文件授权重开的能力。
