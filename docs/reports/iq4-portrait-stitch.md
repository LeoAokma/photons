# IQ4 竖幅 IIQ 导入与接片

2026-12-15 在 macOS 上用 IQ4 150MP 的五张竖幅原片 P0001633–P0001637 和横幅 P0007775 复测。起点为 `6cf05d7a`。提交可用 `git log --oneline --grep='^IQ4-ORI-'` 定位。本次没有移植外部代码。

| 编号 | 可独立验收的变化 | 依赖 |
| --- | --- | --- |
| IQ4-ORI-01 | 保留 IIQ 显影方向，验证五张竖幅的自动接片与导出 | 既有 Mac IIQ 转换与缓存 |
| IQ4-ORI-02 | 避免相机内嵌竖幅预览被重复旋转，更新旧缩略图 | 以 IQ4-ORI-01 的显影结果作对照 |

## IQ4-ORI-01 显影、接片和旧转换缓存

原片 ImageIO 方向均为 8，存储尺寸 14204 × 10652。图库已分别记录存储尺寸和方向。接片读到的单张尺寸 10652 × 14204 和后背尺寸 40 × 53.4 mm 都正确。随包的 dnglab 0.8.0 却把中间 Bayer DNG 的方向写成 1。接片按单张矩形缩放横向的显影像素，导致侧转、比例失真和错误的上下排列。

在 `PhotonsCore/IIQBayer.swift` 中从原片的私有工作副本读取 ImageIO 方向，校验输出 IFD0 的 274 标签类型和数量，必要时只写入两个字节，再发布 DNG。像素阵列、原片和 5440 后背规格保持不变。普通显影、LCC 原始通道和临时灰片使用同一转换逻辑。`IIQImageCache.swift` 在原有目录锁内核对命中项，只重建方向不一致的转换文件。无需重新导入。回退本项后新转换将再次丢失方向，已生成的正确缓存可能仍能正常使用。

### 本轮复现与验证

- 用 `scripts/bundle-iiq.sh` 提取并签名仓库内的转换器，两个摘要校验通过。设置 `PHOTONS_IIQ_HELPER`、`PHOTONS_TEST_IIQ`（P0007775）、`PHOTONS_TEST_IIQ_PORTRAIT`（P0001633）、`PHOTONS_TEST_IIQ_STITCH`（五张原片所在目录）和 `PHOTONS_LANGUAGE=zh-Hans`。
- 修复前 `swift test -c release --filter IQ4LCCTests.testPortrait` 的一项测试报告 6 处失败，含 RAW 输出宽高相反、LCC 方向错误和灰片尺寸不符。
- 修复后 `swift test -c release --filter 'IIQBayerTests|IQ4LCCTests|IQ4LibraryTests'` 通过 8 项，无跳过。新增 `IIQBayerTests` 对 8 种方向、异常标签和旧缓存的检查，`IQ4LCCTests` 覆盖竖幅 RAW、LCC、五张自动接片和导出渲染。既有横幅导入、编辑、JPEG 导出、切库及灰片测试也在本轮运行。
- 用本机 Release 模块调用 `PanoramaEngine.analyze`，不提供位移提示。修复前画布为 10678 × 27993，修复后为 20996 × 14239，五帧沿水平方向展开。将接片快照编码、解码后调用 `renderComposite`，长边 2048 的结果由 782 × 2048 变为 2048 × 1389。
- 使用 `PanoramaEngine.export` 写出临时全尺寸 16 位 TIFF，回读尺寸 20996 × 14239，清单五帧方向全为 8，传感器均为 40 × 53.4 mm。与同目录参考 JPG 对看，建筑朝向与比例一致。参考图为 20996 × 14232，画布高度相差 7 像素，未要求裁边、曝光或色彩与参考图一致。
- 对照预览和运行日志仅保存在本机 `local/iq4-orientation-1215/`，原片与导出图不进入 Git。实拍覆盖 IQ4 150MP 方向 1、8，其他方向仅验证标签写入。未测试其他后背、iPad 或 TestFlight。
