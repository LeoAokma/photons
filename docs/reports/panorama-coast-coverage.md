# 海岸移轴接片和未覆盖区域裁切

在本机正在使用的 Panorama-Demo 图库中只读定位 CFV 100C 原片。原始文件、用户图库和旧导出保持原样。实现基于本仓库 `7dc181b5`，无外部移植。实拍测试只从环境变量指定的位置读取原片，不提交照片。

| 编号 | 验收目标 | 依赖 | 本地提交 |
| --- | --- | --- | --- |
| PANO-01 | 两组海岸原片自动和同高接片，双向核验边缘 | 无 | `fca56ecd` |
| PANO-01b | 缺少独立证据时，双帧手动排布沿用移轴读数和绑定 | PANO-01 后执行 | 本节首次提交 |
| PANO-02 | 切换裁切后立即显示有效区域和尺寸 | 与配准独立 | 待实现 |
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
