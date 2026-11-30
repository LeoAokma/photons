# 图库内的技术相机拍摄标注

| 编号 | 验收目标 | 依赖 |
| --- | --- | --- |
| CAP-01 | 每张照片在图库内独立保存可空器材及拍摄读数 | build 18 |
| CAP-02 | Mac 和 iPad 照片信息下提供可选标注编辑器 | CAP-01 |
| CAP-03 | 编译并在安装版验证实际填写、重开与源文件完整性 | CAP-02 |

## CAP-01 · 图库存储

图库 v7 → v8 新增 capture_annotations。每行由 assets.id 关联一张照片，机身和镜头各存数据库标识和当时名称。shift_x_mm、shift_y_mm、tilt_deg、swing_deg 均可独立为 NULL；零和带符号的小数按数值保存。整行清空会删除标注。读写走 Catalog.dbQueue，事务会拦截并发窗口的过时写入。此表与 EXIF、XMP、调色和导出表分开。

本次 swift test 定向运行 CatalogTests.testCaptureAnnotationMigratesAndPreservesOriginalMetadata、testPendingMigrationTakesSnapshotFirst 和 CatalogSmokeTests，三项通过。覆盖从 v7 升级、既有照片、重开、部分字段、读写冲突、非法数值、清空、原始 JPEG 字节和入库 EXIF/XMP 一致。旧版 Photons 遇到已升级的 v8 图库会提示版本过新；打开旧库升级前沿用原有备份机制。
