# IQ4 竖幅接片预览与版本升级

2026-12-19，基于 Mac 0.4.5（1）`f25f3ad2`。编号为提交标题前缀，可用 `git log --oneline -- docs/reports/iq4-library-upgrade.md` 定位。用户希望先核对老图库，明确问题出现在接片合成预览，同时要求每次版本更新时重新生成预览。各项没有外部代码移植、PR 或 issue。

| 编号及提交 | 验收点 | 依赖 |
| --- | --- | --- |
| IQ4-LIB-01 | 用旧库、真实原片、旧 Bayer 缓存及受控元数据冲突对照 | f25f3ad2 |
| IQ4-PANO | 接片按原始像素和拍摄方向确定画幅，防止拉伸 | IQ4-LIB-01 |
| IQ4-LIB-02 | 每个 Mac 版本和构建首次开库时更新图库预览 | IQ4-LIB-01，使用 IQ4-PANO 的显影结果 |
| IQ4-LIB-03 | 回归切库、重开、原片重连与接片预览 | IQ4-PANO、IQ4-LIB-02 |

## IQ4-LIB-01 旧库升级与故障边界

使用本机 `local/iq4-upgrade-045/` 中隔离的 SwiftPM XCTest 探针。分别提取 0.4.4（1）`23f14353`、0.4.4（2）`9b893e2b`、0.4.5（1）`f25f3ad2` 的 Sources，用相同固定版本的 GRDB、项目依赖和内置 dnglab。通过 `swift test --package-path … --filter UpgradeProbe` 驱动真实 CatalogSession、ThumbnailProvider、RAWDecoder 和 PanoramaEngine。测试使用引用导入，不改原片或用户图库。历史版本用对应源码运行，未从 TestFlight 安装。保留本机脚本和日志，不提交照片或生成的图库。

- 素材为“澹宁堂接片导JPG测试”下 P0001633–P0001637。图库 A 由 build 1 建立，使用同一个包路径升级。单张和图库测试中，build 1 全部记录方向 8，但产生 512 × 384 预览、14204 × 10652 的横向显影。build 2 首次显示时全部换键，生成 384 × 512 预览，方向 8，显影 10652 × 14204。切至空库 B 再切回 A，结果正确。
- 0.4.5（1）打开该库时命中正确的竖幅缩略图。切库、清预览缓存、从测试库移除并重新引用导入 P0001633 后均正常。测试中的离线单图占位也为 384 × 512。此次发布间显影算法指纹已变，旧 HD 家族按原有布局规则清理。日志为 `1.log` 至 `3.log`。
- 接片窗口通过 `EditorWindowController.panoramaAction` 将原片 URL 传给 `PanoramaEngine.analyze`。普通移轴预览经 `LCCProfileBuilder.linearImage` 重新显影，使用完整像素和拍摄方向。已有图库的缩略图、原片转出的 Bayer DNG、窗口中的合成预览是三个不同的数据来源。单独删缩略图无法保证接片方向修复。

### 接片窗口的合成预览

再次用 build 1 单独创建含五张原片的测试库。对三个版本逐一从该库取原片 URL，显式恢复 build 1 生成的 Bayer 缓存到每个隔离测试进程，再调用接片窗口相同的 `PanoramaEngine.analyze`，无手动移轴提示。保存 `plan.preview`，见本机 `portrait/` 及 `pano-*.log`。每次读取五张的方向均为 8，单帧目标 10652 × 14204，后背 40 × 53.4 mm。

| 版本 | 合成预览 | 画布 | 表现 |
| --- | --- | --- | --- |
| 0.4.4（1） | 687 × 1800 | 10678 × 27993 | 显影侧转，错误纵向排列 |
| 0.4.4（2） | 1800 × 1221 | 20996 × 14239 | 竖幅单帧，水平排列 |
| 0.4.5（1） | 1800 × 1221 | 20996 × 14239 | 竖幅单帧，水平排列 |

上述测试不能复现纯粹因沿用旧库导致的升级后拉伸。为检验对宽高语义的依赖，另在隔离副本中只交换 EXIF 0xa002 与 0xa003 的两个 SHORT 值，模拟外部元数据已按显示方向记录尺寸。传感器有效尺寸仍为 14204 × 10652，方向仍为 8，像素未动。0.4.5（1）的接片对副本再次交换宽高，得到错误的 14204 × 10652 横向目标，两个方向独立缩放使单帧变形，合成画布 27996 × 10678。用副本设置 PHOTONS_TEST_IIQ_STITCH，运行 `swift test -c release --filter IQ4LCCTests.testFivePortraitFramesRegisterAcrossTheHorizontalAxis` 报告 6 处断言失败。另存 `swap-preview-before.preview.jpg`。这是受控条件下的复现，不能据此判定内测用户的文件或操作。该项仅记录结果，回退不改变程序。
