# Photons Studio 0.3.5（26）双平台 TestFlight

发布的功能源码为 `b68a66bb078edddcb6a3d6d860be4f39fea768b8`。两个平台使用同一 App Store Connect 应用 Photons Studio（6835570029）和标识符 `com.leoaokma.photons`。本次包含独立 LCC 白板与实拍分流、混合校正和预览/导出改动。[43XL、60XL 的测试和限制](lcc-single-20261201.md)。

| 追踪编号 | 交付 | 依赖 |
|---|---|---|
| TF26-IPAD | iPadOS 分发签名、归档校验及上传回执 | 功能源码 |
| TF26-MAC | macOS 分发签名、归档校验及上传回执 | 功能源码 |
| TF26-GROUPS | 在内置浏览器核对处理结果、测试说明、两组分配和外测状态 | 两个平台上传并处理完成 |

## TF26-MAC

Apple Silicon Release 应用使用 Mac App Store 分发证书签名后归档。应用内的版本为 0.3.5（26），Git 标记为 `b68a66b`。本次核验包括严格签名、描述文件对应的 App ID、主程序和三个 helper 的 dSYM UUID、沙盒内实际执行全景 worker、七份内置镜头配置的 SHA-256 及包内没有样片 RAW。主程序 UUID 为 `FF34D7A4-8FCD-3B93-992C-148D3594C9B6`。本次 release 工具使用既有 Mac 发布流程，没有改动产品源码。

使用 `xcodebuild -exportArchive` 单独上传该 macOS 归档，Apple 于纽约时间 2026-12-01 01:16:14 返回 `Upload succeeded`，随后 `EXPORT SUCCEEDED`。本地签名与上传核验不包含从 TestFlight 下载安装的实机测试。还原本地提交不会撤回 Apple 上的构建。

## TF26-IPAD

iPad 归档采用相同功能源码，使用 Studio.xcconfig 对通用 iOS 设备编译 Release，限定仅 iPad、最低 iPadOS 18，关闭打包测试样片。严格签名、App Store 分发描述文件、主程序及 dSYM UUID、七份镜头标定 SHA-256 与原始照片排除检查均通过。主程序 UUID 为 `7E067DAD-B4B0-3B5B-9D1E-803603F21B02`。

`xcodebuild archive` 返回 `ARCHIVE SUCCEEDED`。`xcodebuild -exportArchive` 于纽约时间 2026-12-01 01:16:16 收到 `Upload succeeded` 和 `EXPORT SUCCEEDED`。Mac 上传记录在 TF26-MAC。本次未在实体 iPad 重新安装该 TestFlight 归档。
