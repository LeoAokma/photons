# Mac 0.3.6 build 1 的 LCC 颜色与预览黑块

起点为本地 `main` 的 `a99d6194`，对应 Mac 与 iPad 0.3.6（1）Developer Beta。用户确认在 Mac 看到问题。两项可独立验收和回退。

| 追踪编号 | 验收条件 | 提交定位 |
| --- | --- | --- |
| LCC-01 | RAW 有配对白板时用它测白，无配对时保留拍摄白点。预览和导出的颜色一致 | `d6d0e17f` |
| PREVIEW-01 | 在 Mac 预览表面复现黑块，用像素读回验证修复 | `git log -1 --grep='^PREVIEW-01 Match Mac preview'` |

## LCC-01 · 按相机通道选择白平衡基准

0.3.6（1）的独立 LCC 把原始文件解码器的色温、色调当作手动输入送给临时 CFA DNG 解码器。这个覆盖也优先于当前配对白板的实测白点。没有配对白板的全景自动白平衡会根据画面较亮的一半估计照明，主体颜色也会参与估计。

现在手动白平衡优先。自动模式从已校正的配对白板测白，传统模式使用本次实际选中的白板。没有配对时，在用于显影的 DNG 解码器里读取源文件记录的相机白点（AsShotNeutral）。多个 RAW 继续共用一组白平衡；缺少有效白点的帧才回退到场景估计。预览、导出快照和导出清单采用同一组显影参数。

本次变更涉及 PhotonsExtensions 的 CameraMosaic、PhotonsPanorama 的 LCC 显影和清单、Mac 独立手动对齐入口以及 LCCCameraTests。测量配置、移轴解算和各通道空间增益沿用 build 1。该修复针对 Bayer RAW。已显影的 RGB TIFF 保留文件自身的白平衡。没有配对白板时，原片本身带有的暖色也会保留。没有用户的原片，无法确定实际照片经过哪条路径。

| 样本与测量域（线性 sRGB） | 输入 R/G，B/G | build 1 校正 | 修复后校正 |
| --- | --- | --- | --- |
| CFV 100C，43XL + 2i，零移轴 3FR，画面中心，无配对 | 1.0424，0.9710 | 0.8991，1.0445 | 1.0469，0.9726 |
| 合成 RAW，故意设暖的拍摄白平衡，传统配对白板，画面中心 | — | 1.4896，0.5778 | 预览 1.0008，1.0016；导出 TIFF 重读 1.0016，1.0025 |
| IQ4 P0007775 实拍灰板，用同一曝光的副本作传统参考，中央 80% × 80% 区域中位数 | 1.0989，0.9779 | 此实验未重跑旧版 | 1.0000，1.0000 |

CFV 样本的原始解码器与中间 DNG 解码器分别把同一个相机白点表示为 5790 K / tint −8.29 和 6635 K / tint +2.15。光轴附近的实测色比验证了跨解码器使用相机白点的结果。IQ4 的同曝光实验检验中性与均匀性，独立拍摄的色卡精度和用户原片的绝对颜色尚未验证。

本次在 Mac 上执行 `swift build -c release --build-tests -Xswiftc -enable-testing`、`swift build -c release --target PhotonsPanoramaTests -Xswiftc -enable-testing`，再用 `xcrun xctest -XCTest` 选择 Release 测试包中的用例。两项新增回归在原实现均失败。修复后的 LCCCameraTests 和 LCCMixedGainTests 共 13 项、BostonRegistrationTests 中 591–592 去鬼影和 593–594 高光导出共 2 项、StandaloneLCCPreviewTests 的 3 项 Mac 窗口测试均通过，无跳过。实拍夹具来自本机 Boston、Lens Test 和 IQ4 test 目录。本项无前序修复依赖，无外部移植或 PR。未运行全量测试与实体 iPad。

## PREVIEW-01 · Mac 预览纹理上传

在共享 Metal 预览上，用 ImageIO 重读实际导出的 16 位整数 RGBA TIFF，中央亮灰块的线性红色通道为 0.624994。build 1 的预览把同一像素读成 −0.007809，显示为黑块。另在独立 LCC 使用的 PanoramaHDRPreviewView 上测试大端序半精度浮点图，值为 0.625 的亮块被读成约 0.0000034。两种格式都可能是每像素 64 位，旧版只检查位数就直接按本机小端半精度浮点数上传。

PhotonsUI 的 ThumbnailMetalSurface 现在检查分量类型、字节序、通道顺序、色彩空间和行跨度，并持有 CGDataProvider 返回的数据直至 Metal 完成复制。其他格式由同一 Metal 队列上的 Core Image 转换为线性 Display P3。独立 LCC 与全景的 PanoramaHDRPreviewView 共用这套上传逻辑；图库和放大预览的缩略图也使用它。导出像素渲染有独立路径。

复现输入包括一张带亮灰矩形的 TIFF 和一张大端序 HDR 测试位图。另检查了 IQ4 P0007775 的全尺寸 Capture One TIFF 与 Bayer DNG。两份实拍输入在修复前均未重现随机黑块。缺少内测用户的原片和截图，无法判定现场现象与上述格式问题是否同源。

本次 Mac Release 运行 `swift build -c release --build-tests -Xswiftc -enable-testing` 成功。在 `.build/release/PhotonsUITests.xctest` 运行 ThumbnailPQOrientationTests、PanoramaHDRTests、StandaloneLCCPreviewTests、PreviewFlicker363Tests，以及 ThumbnailHDRCacheTests 中的真实窗口与 HDR 方向测试。21 项中 19 项通过；2 项旧的预览闪动测试要求本机缺失的 L1030433.dng，XCTest 标记跳过。两项新增像素回归均通过，包括实际输出 TIFF 的解码值与预览纹理逐点比较。大端序半精度样本的预览中心恢复为 0.625。两项新增测试另以 10 个全新 XCTest 进程重复，共 20/20 通过。

对 IQ4 的两份实拍输入，在修复前后分别切换原图、校正、原图、校正，各读回四次 1800 × 1350 的 Mac 预览纹理。中央 90% × 90% 均无非有限值或三通道最大值低于 0.001 的像素。这项测试覆盖固定文件和机器。PREVIEW-01 仅涉及 Mac 显示，可独立回退，无外部移植或 PR；未执行全量测试。
