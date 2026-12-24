# 海岸移轴接片和未覆盖区域裁切

在本机正在使用的 Panorama-Demo 图库中只读定位 CFV 100C 原片。原始文件、用户图库和旧导出保持原样。实现基于本仓库 `7dc181b5`，无外部移植。实拍测试只从环境变量指定的位置读取原片，不提交照片。

| 编号 | 验收目标 | 依赖 | 本地提交 |
| --- | --- | --- | --- |
| PANO-01 | 两组海岸原片自动和同高接片，双向核验边缘 | 无 | `fca56ecd` |
| PANO-01b | 缺少独立证据时，双帧手动排布沿用移轴读数和绑定 | PANO-01 后执行 | `2cb75e50` |
| PANO-02 | 切换裁切后立即显示有效区域和尺寸 | 与配准独立 | `81984f5e` |
| PANO-03 | 导出与预览使用相同的像素裁切 | PANO-02 | `5fa35a1b` |
| PANO-04 | 单独组装并核验本机 Mac 应用，保留运行中的旧版 | PANO-01、01b、02、03 | 本节所在提交 |

## PANO-01　双帧大幅横移的静态边缘

在原先的 `PanoramaEngine.analyze` 上两组原片均无法自动配准。只绑定同高或附加左右端点仍然失败。1470 → 1469 需要向右放置第二张，1455 → 1454 需要向左。对 2,048 像素宽的细预览，正确位置的整块重叠梯度相关约为 0.59、0.23。海水在五秒间隔内发生变化，岸线仍有局部一致的细节。

在 `TranslationRegistration` 中将细预览两侧各四分之一单独分配特征预算。每个方向要求至少 12 个一致特征和高局部相关，其中至少 10 个通过单点邻域复核，且在二维上有足够分布。正反向偏差须在一个细预览像素以内，两种左右顺序同时成立则拒绝。仅在两张横向移轴常规匹配失败后由 `PanoramaEngine` 和 `PanoramaSliceRegistration` 调用。保留原有读数提示、同高的微小机身倾角、透视和多张条带流程。没有静态特征时仍不强行自动拼接，不能消除波浪运动或近景视差。

实拍原生结果如下。原点差按表内顺序计算，坐标向右和向下为正。

| 输入 | 第二张相对第一张的位移（像素） | 完整画布（像素） |
| --- | --- | --- |
| 1470 → 1469 | +9,621.87，+77.95 | 21,286 × 8,828 |
| 1455 → 1454 | −9,647.50，−28.12 | 21,312 × 8,779 |

本次以 `swiftc -O -whole-module-optimization -enable-testing` 编译 PhotonsPanorama，并用 `xcrun xctest local/pano-sea/PhotonsPanoramaTests.xctest` 直接运行 PanoramaMarginTests、PanoramaAxisBindingTests、PanoramaShiftHintTests、PanoramaPlacementTests、TranslationConsensusTests、BoardwalkSixFrameTests。18/18 通过，无跳过。提供了 PHOTONS_COAST_DIR 和 PHOTONS_NYC_BINDINGS_DIR。两对各自正反顺序 × 自动、仅同高、同高加端点，共 12 次成功。另测无关噪声、局部静态重叠和两种顺序都成立的歧义。日志见本机 `local/pano-sea/{old,new,early2}.log`。独立回退只移除该重试，未实测纵向大幅移轴。

## PANO-01b　无匹配证据的双帧草稿

继 `fca56ecd`。原来两个独立图块总是上下错开 85%。`PanoramaSliceRegistration` 仅为保留可移动图块的双帧草稿套用同高、同列和可重叠的毫米相对读数。只有同高时默认左右展开。无约束仍保留原有错开方式。草稿保留两个可移动图块和未验证状态，须用户显式接受。不改变已配准照片的几何或多图分组。

本次重新以 `swiftc -O` 构建并直接运行 `xcrun xctest` 的 PanoramaPlacementTests、PanoramaShiftHintTests，6/6 通过，无跳过。包括空白图、单轴和双轴读数、过大位移及纽约九张实拍的拖动、吸附与确认。日志 `local/pano-sea/test01b.log`。未重测设备触控。可独立回退，保留自动配准改进。

## PANO-02　有效区域预览

旧开关只影响导出时的编辑记录。现在 `PanoramaCoverage` 将最大覆盖矩形换算成原生画布左上坐标，保留 LCC 裁切偏移，按完整像素向内取整。`PanoramaEngine` 和 `PanoramaModel` 缓存半浮点预览的裁切区域。Mac 的 PanoramaWindowController 和 iPad 的 MobilePanoramaWorkspace、MobileWorkspaceModel、MobileEngine 在切换时同步预览、缩放尺寸和直方图。取消勾选可立即恢复，原始配准、LCC 和接缝未改。实体像素导出由 PANO-03 接入，回退此项须先回退 PANO-03。

- 纽约 1168–1171 首轮出现右侧一列共 385 个透明像素。低分辨率遮罩在格子中心采样，最后半格还可能有空白。现将原生矩形限制在最外层有效采样中心内，边界宁可少取少量像素。复测该组通过。海岸实拍 1470–1469、1455–1454、1472–1471 和 1459–1456 的整幅预览分别有 10,569、2,445、8,932、1,702 个全透明像素，勾选后均为零。前两组裁后原生尺寸分别为 21,264 × 8,614 和 21,290 × 8,693。
- 本次 `swift build -c debug --target PhotonsUI` 成功。直接运行优化构建的 XCTest（PanoramaProvenanceTests、PanoramaTests.swift、PanoramaToneTests），22 通过、2 个外部 RAW 集未指定跳过、0 失败。包括 LCC 上边缺口、HDR、开关、刷新和纽约四张实拍。Mac Debug 的 PanoramaHDRTests 10/10。较早排队的 Release SwiftPM 命令复用了旧模块并在编译新增测试时失败，上述重建使用一致版本。
- iPad Pro 11-inch (M5) 模拟器运行 `bash local/pano-sea/ipad02`，裁切与亮度、接缝更新，显示模式缓存，关闭复原 3/3 通过。此轮 iPad 构建早于最外半格修正，后续导出验证再次构建。日志在 `local/pano-sea/{test02final,preview02final,ipad02,combined02}.log`。未测试实体 iPad。该功能处理覆盖缺口，不自动去除照片内容中的暗景或暗角。

## PANO-03　导出实际裁切像素

依赖 PANO-02 `81984f5e`。旧版只把初始编辑裁切写进 `initialCrop`，其他软件打开导出文件仍然看见整个画布。现在从工作区计划生成导出副本，保留来源、接缝、标定原点与全幅画布。勾选时，`PanoramaModel`、`PanoramaSnapshot` 固定原生矩形，`PanoramaEngine` 在最后合成时将其从左上坐标转为 Core Image 左下坐标并重置原点。`PanoramaManifest.crop` 记录导出像素在原始画布中的实际范围，回读不再应用第二道初始编辑。旧文件的编辑字段和旧快照继续可读。取消勾选则沿用原有画布及独立的 LCC 选择。已写出的裁切文件无法从文件内还原矩形外的像素。

Mac 的 PanoramaWindowController、PanoramaExport 和 iPad 的 MobileEngine、MobileTools 同步导出表单、大小估算、长边缩放与内存预算。中英文提示、导览和 README 说明勾选的效果。同步更新 PanoramaProvenanceTests、PanoramaJobTests 和 IPadEngineTests。可独立回退此项恢复原导出行为。运行中的后台任务需使用与提交任务时相同的 worker。

### 原片验证

默认自动移轴、未附加镜头配置。对齐后将裁切的导出计划通过 JSON 快照往返，再用生产引擎写出全分辨率线性 DNG。下表链接均指向本机验证目录。预览 JPEG 仅供浏览，亮度显示与不同 RAW 软件的显影可能有差异。

| 原片 | 全分辨率 DNG | 预览 | 外边采样 |
| --- | --- | --- | --- |
| 1470–1469 | [21,264 × 8,614](../../local/pano-sea/B0001469-1470-crop.dng) | [完整](../../local/pano-sea/1470-full.jpg) · [裁后](../../local/pano-sea/1470-crop.jpg) | 59,756 点，纯黑 0 |
| 1455–1454 | [21,290 × 8,693](../../local/pano-sea/B0001454-1455-crop.dng) | [完整](../../local/pano-sea/1455-full.jpg) · [裁后](../../local/pano-sea/1455-crop.jpg) | 59,966 点，纯黑 0 |

逐份核对 DNG 原生 SubIFD 尺寸、清单、两张来源和 2,856 个无损图块的起止标记。FFmpeg 逐份独立解码全部边缘与中心共 233 个图块，统计最外层像素，四角按相邻两条边分别计数。另用实际 Release worker 将 1470–1469 导出为 16 位 TIFF，长边 2,367。关闭裁切时 2,367 × 982，纯黑 17,080 点。打开后 2,367 × 959，纯黑 0，回读坐标和计划一致。验证目录 `local/pano-sea/` 下有 field.log、verify.log 和 workertest.log。仅以这两张全景为实拍样本，不承诺任意照片的暗色像素为非黑。

### 本次测试

- `swift build -c release` 构建 Mac 主程序和 worker 成功，有现有编译警告。用 `swiftc -O` 构建的引擎直接运行 `xcrun xctest`，覆盖 PANO-01 的六组及 PanoramaProvenanceTests、PanoramaTests.swift、PanoramaToneTests。43 项中 41 通过，2 项因未指定私有 RAW 和 Boston 亮度样片跳过，0 失败。此前 Debug 的长时间原片重跑已停止，未计作通过，全部海岸和纽约用例在本轮优化构建中跑完。
- `swift test -c debug --filter 'PanoramaJobTests|PanoramaHDRTests|PanoramaProvenanceTests.testCoveragePreview|PanoramaMarginTests.testOnlyASmall|PanoramaPlacementTests.testUnmatched'`，18 项中 16 通过，两个 Boston 外部用例跳过，0 失败。包括 DNG 与 TIFF 真实裁切、旧 initialCrop 文件回导与撤销、LCC 输出范围、快照检查及显示。两轮有重叠用例，不合计。
- `bash local/pano-sea/ipad03` 在 iPad Pro 11-inch (M5) 模拟器重建，4/4 通过。含原生 TIFF、长边 419 的 DNG、回导不重复裁切、内存限制、预览亮度与接缝刷新。未跑实体机或所有码流组合。日志位于 `local/pano-sea/{mac03,test03,worker03,ipad03}.log`。

## PANO-04　本机交付与复核

以干净的 `5fa35a1b` 为源码基准，包含 `fca56ecd`、`2cb75e50`、`81984f5e`。运行 `bash local/pano-sea/package`，借助 `scripts/bundle-app.sh release` 在本机验证目录生成 [Photons Studio Panorama Local.app](../../local/pano-sea/Photons%20Studio%20Panorama%20Local.app)。保留 0.4.5（6）本机标记和 ad hoc 签名。程序版本戳为 `5fa35a1`。未改动当前运行的本机版，未向正在使用的图库写入，未自动启动第二个主进程。要使用更新，可正常退出旧版后打开此包。回退时仍可打开原来 Applications 下的 Local 版。

本次 `codesign --verify --deep --strict` 成功。主程序与 worker 的 UUID 均与 Release 一致，4 个工具签名、双语资源、14 份色表和 11 份 MTF 表验证通过。用包内的 worker 重跑上述 1470–1469 两次 TIFF 导出，尺寸、清单和纯黑像素统计均一致。日志见 `local/pano-sea/package.log`。没有在新版主窗口重新操作用户图库，未发布或推送。此项只提交记录，可用 `git log -1 --grep='^PANO-04 '` 定位。撤回记录不会删除本机产物。
