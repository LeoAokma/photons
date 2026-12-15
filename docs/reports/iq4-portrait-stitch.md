# IQ4 竖幅 IIQ 导入与接片

2026-12-15 在 macOS 上用 IQ4 150MP 的五张竖幅原片 P0001633–P0001637 和横幅 P0007775 复测。起点为 `6cf05d7a`。提交可用 `git log --oneline --grep='^IQ4-ORI-'` 定位。本次没有移植外部代码。

| 编号 | 可独立验收的变化 | 依赖 |
| --- | --- | --- |
| IQ4-ORI-01 `17853f1f` | 保留 IIQ 显影方向，验证五张竖幅的自动接片与导出 | 既有 Mac IIQ 转换与缓存 |
| IQ4-ORI-02 `657ac209` | 避免相机内嵌竖幅预览被重复旋转，更新旧缩略图 | 以 IQ4-ORI-01 的显影结果作对照 |
| IQ4-ORI-QA | Mac 本地试用包及验收记录 | IQ4-ORI-01、IQ4-ORI-02 |

## IQ4-ORI-01 显影、接片和旧转换缓存

五张竖幅原片的 ImageIO 方向均为 8，存储尺寸 14204 × 10652。图库已分别记录存储尺寸和方向。接片读到的单张尺寸 10652 × 14204 和后背尺寸 40 × 53.4 mm 都正确。随包的 dnglab 0.8.0 却把中间 Bayer DNG 的方向写成 1。接片按单张矩形缩放横向的显影像素，导致侧转、比例失真和错误的上下排列。

在 `PhotonsCore/IIQBayer.swift` 中从原片的私有工作副本读取 ImageIO 方向，校验输出 IFD0 的 274 标签类型和数量，必要时只写入两个字节，再发布 DNG。像素阵列、原片和 5440 后背规格保持不变。普通显影、LCC 原始通道和临时灰片使用同一转换逻辑。`IIQImageCache.swift` 在原有目录锁内核对命中项，只重建方向不一致的转换文件。无需重新导入。回退本项后新转换将再次丢失方向，已生成的正确缓存可能仍能正常使用。

### 本轮复现与验证

- 用 `scripts/bundle-iiq.sh` 提取并签名仓库内的转换器，两个摘要校验通过。设置 `PHOTONS_IIQ_HELPER`、`PHOTONS_TEST_IIQ`（P0007775）、`PHOTONS_TEST_IIQ_PORTRAIT`（P0001633）、`PHOTONS_TEST_IIQ_STITCH`（五张原片所在目录）和 `PHOTONS_LANGUAGE=zh-Hans`。
- 修复前 `swift test -c release --filter IQ4LCCTests.testPortrait` 的一项测试报告 6 处失败，含 RAW 输出宽高相反、LCC 方向错误和灰片尺寸不符。
- 修复后 `swift test -c release --filter 'IIQBayerTests|IQ4LCCTests|IQ4LibraryTests'` 通过 8 项，无跳过。新增 `IIQBayerTests` 对 8 种方向、异常标签和旧缓存的检查，`IQ4LCCTests` 覆盖竖幅 RAW、LCC、五张自动接片和导出渲染。既有横幅导入、编辑、JPEG 导出、切库及灰片测试也在本轮运行。
- 用本机 Release 模块调用 `PanoramaEngine.analyze`，不提供位移提示。修复前画布为 10678 × 27993，修复后为 20996 × 14239，五帧沿水平方向展开。将接片快照编码、解码后调用 `renderComposite`，长边 2048 的结果由 782 × 2048 变为 2048 × 1389。
- 使用 `PanoramaEngine.export` 写出临时全尺寸 16 位 TIFF，回读尺寸 20996 × 14239，清单五帧方向全为 8，传感器均为 40 × 53.4 mm。与同目录参考 JPG 对看，建筑朝向与比例一致。参考图为 20996 × 14232，画布高度相差 7 像素，未要求裁边、曝光或色彩与参考图一致。
- 对照预览和运行日志仅保存在本机 `local/iq4-orientation-1215/`，原片与导出图不进入 Git。实拍覆盖 IQ4 150MP 方向 1、8，其他方向仅验证标签写入。未测试其他后背、iPad 或 TestFlight。

## IQ4-ORI-02 图库和 LCC 预览

提交用 `git log -1 --oneline --grep='^IQ4-ORI-02 '` 定位。依赖 IQ4-ORI-01（`17853f1f`）提供方向正确的显影图，未编辑时仍直接显示内嵌预览。

原片中的预览像素已经转正。先前 Core Image 和 ImageIO 两条路径又各自应用一次原片方向。`PhotonsCore/PreviewImage.swift` 统一检查方向与预览形状，竖拍 IIQ 的竖幅预览直接使用，仍按横向传感器顺序存放的预览继续旋转。保留原始方向值供调用方核对。`PhotonsPanorama/LCCProfileBuilder.swift` 在创建灰片时复用同一路径。

`PhotonsCatalog/ThumbnailCache.swift` 给 IIQ 内嵌预览、渲染缩略图及高清 JPEG 的缓存键加上版本标识，保留原有内容哈希和编辑指纹。图库删除照片时清理新旧两代预览。同步更新 `ThumbnailProvider`、Mac 应用和界面测试的缩略图检查、`photonsctl thumbs`。其他格式保持原有键。第一次重建需要原片在线。已导出的照片不会自动改写，旧接片需用原片重新接片。回退本项会恢复旧的缓存键与重复旋转行为，不影响 IQ4-ORI-01 的显影修复。

### 本轮验证

对五张竖幅逐一调用 `RAWDecoder.preview` 的 auto、filter 和 thumbnail，以及 `LCCCreationFrame`。结果如下，单位为像素。

| 样片 | 图库修复前 | 图库修复后 | LCC 修复前 | LCC 修复后 |
| --- | --- | --- | --- | --- |
| P0001633–P0001637，每张 | 512 × 384 | 384 × 512 | 320 × 240 | 240 × 320 |
| P0007775 横拍 | 512 × 384 | 512 × 384 | 320 × 240 | 320 × 240 |
| small-rggb.dng 方向 8 | 170 × 256 | 170 × 256 | 320 × 320 | 320 × 320 |

`IQ4LibraryTests` 使用临时图库做真实导入、缩略图占位、编辑、高清预览、单张 JPEG 导出和切库检查。编辑前未生成 Bayer 缓存，编辑后横、竖幅分别导出 2048 × 1536 和 1536 × 2048。首轮用小写 `photos` 传入路径，两个用例的 URL 字符串与系统返回的 `Photos` 大小写不同。使用磁盘目录名重新执行 `xcrun xctest -XCTest PhotonsUITests.IQ4LibraryTests .build/debug/PhotonsUITests.xctest`，两项均通过，未更改路径断言。

沿用第一项的原片和转换器，另设 `PHOTONS_TEST_RAW` 为 `Tests/Fixtures/small-rggb.dng`。本轮 Debug 命令为

```sh
swift test --filter 'IIQBayerTests|IQ4LCCTests|IQ4LibraryTests|ThumbnailCacheTests|ThumbnailHDJPEGTests|ThumbnailRetentionTests|ThumbnailOrientationTests|ThumbPreviewSourceTests|LCCSensorFormatTests'
```

首轮 54 项通过，上述 2 项路径断言失败，1 项缺少外部接片样本而跳过。用上述五张 IIQ 的全尺寸 TIFF 设置 `PHOTONS_GEOMETRY_PANO`，再运行 `xcrun xctest -XCTest PhotonsPanoramaTests.LCCSensorFormatTests .build/debug/PhotonsPanoramaTests.xctest`，5 项通过，含首次跳过的画布读取测试。合并两次补测并按用例去重，57 项均有通过结果。未跑全仓测试。合成预览用例覆盖方向 6 和 8，实际竖拍样本只有方向 8，未验证其他后背的内嵌预览。

本机执行 `swift build -c release --product Photons --disable-automatic-resolution` 及同参数的 `photons-panorama-worker` 构建，均成功，保留已有编译警告。构建和测试日志位于本机 `local/iq4-orientation-1215/`。未推送或上传 TestFlight。

## IQ4-ORI-QA 本机试用包

本项只记录交付验证，提交按 `git log -1 --oneline --grep='^IQ4-ORI-QA '` 查询。以干净的 `657ac209` 源码和前述两个 Release 构建运行 `scripts/bundle-app.sh release`。通过 `PHOTONS_APP` 将包单独放在 `local/iq4-orientation-1215/Photons-IQ4-657ac209.app`。沿用本地构建默认设置，版本 0.4.4（1），修订号 `657ac20`。未覆盖已安装应用，未改订阅设置。此包为 Apple Silicon 本机临时签名，未公证、上传或分发。

- `codesign --verify --deep --strict` 通过，接片进程及 dnglab 单独验签也通过。`dwarfdump --uuid` 对照主程序和接片进程，两者分别与本次 Release 产物一致。
- 以最新 Release 模块和包内 dnglab 0.8.0 重跑五张接片、内嵌预览与 LCC 缩略图检查。结果与前述尺寸完全一致。2048 像素接片预览与首次修复后的结果 SHA-256 均为 `c3db058ee208948b66c108ea2650b65884858ee1e4b34eadbd25517c5489e70d`。本机同目录的 `before.jpg` 和 `after.jpg` 供对照。
- 本项未在成品窗口中手动操作，原片测试通过引擎和临时图库运行。回退本记录不影响源码或本机应用，试用包可以单独移除。
