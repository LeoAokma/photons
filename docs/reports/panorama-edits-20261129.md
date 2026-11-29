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
