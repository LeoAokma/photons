# Photons Studio 0.3.6（1）LCC 与双平台构建

| 追踪编号 | 独立交付 | 依赖 |
|---|---|---|
| LCC-XBACK-01 | Mac 和 iPad 跨后背校正前确认 | SENSOR-01、SENSOR-02 |
| LCC-IQ4-01 | 60XL、43XL 实测校验和两端内置资源 | SENSOR-02 |
| TF-036-VERSION | 双平台默认版本 0.3.6（1） | 本次发布约定 |
| TF-036-MAC | Mac 分发签名的本地归档与资源校验 | 上述三项 |
| TF-036-IPAD | iPad 分发签名的本地归档与资源校验 | 上述三项 |

## LCC-XBACK-01 · 跨后背校正确认

Mac 与 iPad 的单张、全景校正入口显示标定后背和目标后背，支持取消或继续。同一型号的已知别名按同一后背处理。同意仅对当前配置和输入有效。渲染与定位使用目标的物理尺寸、标定的实际覆盖和可用的测量空间，借用配置时关闭止点尺寸微调。后背同意状态不随配置文件保存。跨后背的颜色和暗角补偿效果仍受两台后背特性影响。

实现涉及 PhotonsPanorama、PhotonsWorkspaceUI、PhotonsUI、PhotonsMobile 及双语资源。依赖型号预设 `1cdf19a8` 和旧标定几何读取 `5c4a284b`。本项提交由 `git log -1 --grep='^LCC-XBACK-01 '` 定位。

本次 Mac Release 使用 IQ4 实拍 DNG 跑 LCCCrossBodyTests、LCCLegacySensorGeometryTests、StandaloneLCCPreviewTests、LCCPostProcessTests、PanoramaManualLCCTests，27 项中 21 项通过、6 项外部夹具跳过。补入 CFV 原片单跑 StandaloneLCCPreviewTests，3 项全部通过，含上轮跳过的 2 项。Mac 实际窗口显示 CFV 和 IQ4 两个后背及两个操作，点继续后产生校正预览。iPad 模拟器 Debug 构建成功。此项未在实体 iPad 操作警告框。回退本项会恢复跨后背拒绝行为。
