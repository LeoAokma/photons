# 图库内的技术相机拍摄标注

| 编号 | 验收目标 | 依赖 |
| --- | --- | --- |
| CAP-01 | 每张照片在图库内独立保存可空器材及拍摄读数 | build 18 |
| CAP-02 | Mac 和 iPad 照片信息下提供可选标注编辑器 | CAP-01 |
| CAP-03 | 编译并在安装版验证实际填写、重开与源文件完整性 | CAP-02 |

## CAP-01 · 图库存储

图库 v7 → v8 新增 capture_annotations。每行由 assets.id 关联一张照片，机身和镜头各存数据库标识和当时名称。shift_x_mm、shift_y_mm、tilt_deg、swing_deg 均可独立为 NULL；零和带符号的小数按数值保存。整行清空会删除标注。读写走 Catalog.dbQueue，事务会拦截并发窗口的过时写入。此表与 EXIF、XMP、调色和导出表分开。

本次 swift test 定向运行 CatalogTests.testCaptureAnnotationMigratesAndPreservesOriginalMetadata、testPendingMigrationTakesSnapshotFirst 和 CatalogSmokeTests，三项通过。覆盖从 v7 升级、既有照片、重开、部分字段、读写冲突、非法数值、清空、原始 JPEG 字节和入库 EXIF/XMP 一致。旧版 Photons 遇到已升级的 v8 图库会提示版本过新；打开旧库升级前沿用原有备份机制。

## CAP-02 · 在照片信息中编辑

依赖 CAP-01（0cf4b319）。Mac 信息卡与 iPad 单张照片检查器共用同一个“拍摄标注”表单。标题下显示当前文件名。机身列表复用 CameraBodyStore，镜头列表复用 LCCProfileStore，因此带不同中心滤镜的同一支镜头可以分开标注。用户可只填一个读数，取消放弃草稿，保存时才写入对应照片。机身或镜头在设备的数据库中移除后，原标注仍可按保存时的名字显示。角度支持带符号小数，移轴使用机身坐标，向右、向上为正。

本次 Mac 的 swift test --filter 'CaptureAnnotation|CatalogSmokeTests' 通过四项用例，包含法语逗号小数点、未知、零、非法草稿和 v7 原图迁移。iPad Pro 11-inch（M5）模拟器的 IPadUITests.testCaptureAnnotationsPersistPartialReadingsAndCancel 通过，从单张检查器保存 0 mm 和 −1.25° 并重开，随后填写另一个未知读数并取消，重开后仍为空。此轮未在实体 iPad 上验证。变更位于 PhotonsWorkspaceUI、PhotonsUI、PhotonsMobile 及中英文资源，仅写入图库标注接口。
