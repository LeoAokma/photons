# 海岸移轴接片和未覆盖区域裁切

在本机正在使用的 Panorama-Demo 图库中只读定位 CFV 100C 原片。原始文件、用户图库和旧导出保持原样。实现基于本仓库 `7dc181b5`，无外部移植。实拍测试只从环境变量指定的位置读取原片，不提交照片。

| 编号 | 验收目标 | 依赖 | 本地提交 |
| --- | --- | --- | --- |
| PANO-01 | 两组海岸原片自动和同高接片，双向核验边缘 | 无 | `fca56ecd` |
| PANO-01b | 缺少独立证据时，双帧手动排布沿用移轴读数和绑定 | PANO-01 后执行 | `2cb75e50` |
| PANO-02 | 切换裁切后立即显示有效区域和尺寸 | 与配准独立 | 本节首次提交 |
| PANO-03 | 导出与预览使用相同的像素裁切 | PANO-02 | 待实现 |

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
