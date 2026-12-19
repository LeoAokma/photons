# IQ4 竖幅和照片库预览修复

本分支以个人仓库已公开的 6eb15a07 为起点。来源编号对应贡献者的开发分支，各项在此单独移植和验证。涉及原片的测试由环境变量 PHOTONS_TEST_IIQ、PHOTONS_TEST_IIQ_PORTRAIT、PHOTONS_TEST_IIQ_STITCH 和 PHOTONS_IIQ_HELPER 指向本机样片与解码工具。提交不包含样片、原始照片库或发行资料。

## PR-03a 保留竖幅 IIQ 的显影方向并识别错误的 Bayer 缓存

来源为个人分支 17853f1f，依赖 公开分支 6eb15a07。旧转换文件可能丢失方向，导致接片时用横图填充竖幅区域。IIQBayer 和 IIQImageCache 保留方向、检查旧缓存，并加入 IIQBayerTests 与 IQ4LCCTests 的显影、LCC 和接片回归。

本次 swift test --filter 'IIQBayerTests|IQ4LCCTests.testPortraitOrientationSurvivesDevelopmentAndPlateConversion' 通过 4 项，使用 IQ4 竖幅原片。

未在此步跑五帧注册或全套测试。后续 PR-03b 和 PR-03c 依赖此项，应先回退后续改动。

## PR-03b 避免重复旋转已转正的 IIQ 预览并隔离旧缩略图

来源为个人分支 657ac209，依赖 PR-03a 7f536236。PreviewImage 比对像素方向与原片。ThumbnailCache 为 IIQ 的预览与编辑缓存更新版本，App、CLI、UI 缩略图和 LCC 统一传入源格式。保留当前分支按需计算摘要的行为。

本次 swift test --filter 运行 IIQBayerTests、ThumbnailCacheTests 及 IQ4LibraryTests.testPortraitImportBrowseEditExportAndSwitchLibraries，27 项通过，含实拍竖幅导入、浏览、编辑、导出和切库。

未验证所有型号的嵌入 JPEG。回退时需先撤销后续缓存隔离与几何修复，旧缓存键可能再次命中。
