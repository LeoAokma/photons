# 2026-11-29 全景导出、可编辑裁切、色温与上游检查

| 追踪编号 | 独立验收目标 | 依赖 |
| --- | --- | --- |
| PANO-PROGRESS | 导出进行期间可见按实际工作更新的进度 | 无 |
| PANO-COVERAGE | 显示未覆盖提示，保留全幅并可选普通编辑裁切 | 共用已有全景导出入口 |
| WB-SCALE | 两端常用色温范围有更长的滑块行程 | 无 |
| UPSTREAM-AUDIT | 对照源仓库，移植可用的编辑、交互与降噪更新 | 前三项完成后执行 |

## PANO-PROGRESS

桌面任务逐条读取正在运行的 worker 的 JSON 事件。Mac 和 iPad 共同按已完成 RAW 解码张数、渲染条带、DNG 实际写入瓦片更新进度。ImageIO 没有提供编码进度回调，进入编码阶段时保留上一读数，写完并回导后才显示完成。改动位于 PhotonsPanorama、PhotonsJobs、PhotonsUI 和 PhotonsMobile，可以独立回退。实现来自本仓库。

验证使用 PhotonsJobsTests.PanoramaJobTests、PhotonsUITests.BackgroundTaskCancellationTests 和 iPad 模拟器的 IPadEngineTests.testPanoramaAlignmentScaledLosslessExportAndMetadata。前两者覆盖保持管道打开的短消息、取消清理和真实编码 worker 的数值事件。iPad 模拟器实际对齐、导出及元数据回读通过。

Mac Release 定向套件实际通过 3 项，未启用 Boston 外部样片的 2 项跳过，零失败。iPad 最终版本复测 1 项通过。没有实体 iPad 的界面录屏验证。

## PANO-COVERAGE

桌面与 iPad 根据接片实际的接缝有效区域统计当前显示范围的缺口，给出近似面积比例。可选裁切使用最大全覆盖轴对齐矩形，在内侧交界处预留一格采样余量。该选项默认关闭。开启后输出保留全部画幅，接片元数据携带归一化裁切。新导入的照片在同一事务写入完整原图及裁切两个历史状态。撤销、重复导入、修改裁切后再输出都沿用普通照片编辑流程。后续普通成片清除初始裁切指令，防止二次裁切。第三方查看器可以直接看到全幅。

- 依据 867b21a0 上的导出入口实现，涉及 PhotonsPanorama、PhotonsExport、PhotonsCatalog、两端工作区和中英文资源。回退不涉及数据库迁移，已经存入的裁切仍是标准照片编辑。
- 本次 Release 的 PanoramaProvenanceTests 7 项和 PanoramaJobTests.testWorkerDNGHDRAndSDRExportProvenanceAndSourceSubfolder 1 项通过。真实 worker 覆盖线性 DNG、HDR HEIC 和 SDR TIFF 的画幅、初始裁切、撤销、重复导入和再次导出。iPad 模拟器的缩放导出与元数据集成测试通过。
- B0001168–B0001171 的移轴配准画幅 18,544 × 12,724，采样未覆盖 0.7191%。建议裁切左边界 0.023976，其余三边保留。实拍长边 1,200 的输出有 6,939 个透明像素，裁切框内为 0。覆盖采样长边约 1,000 格，面积和边界为估计。合成测试另覆盖完整画布、缺角及全部无效。
