# 内置 LCC 白板修正与创建教程

2026-12-07。P01 交付两份内置配置，T01 从 60XL 实测配置生成三页教学内容，T02 接入两端的创建入口。

## LCC-P01 · 把遮挡选择写入内置配置

依赖 LCC-M01（`8b08c339`）。两份 `.photonslcc` 均保留 12 张白板、原始实测通道、渲染网格、缩略图及位置，并增加分段遮挡边界和各自的参考白板。43XL 的相机与渲染空间分别有 24 和 33 条成对边界，60XL 分别有 20 和 32 条。每条边界带有多个横向采样位置，同一条物理边可以有多个有效参照。

| CFV 100C 配置 | 新文件字节数 | SHA-256 |
|---|---:|---|
| 43XL + 2i | 7,971,136 | `4d1ed870a5ce4364ede7c21fafef37c87ac2bdb88bff64d1a7097571119916f4` |
| 60XL + 2i | 7,520,430 | `17d0024433e70ff8703cdccf1d31861d003c24430fa62a6f31f2b48f8b331186` |

`LCCCorrectionField` 按输入摘要复用已保存的选择。测量值、坐标、画幅、通道空间、白板顺序或集合发生变化时，重新分析实际数据。工厂旧文件通过体积和 SHA-256 识别并升级，用户编辑的文件保留。打包回读后去除新增选择，两份配置分别与旧版解码结果逐项相等。既有 IQ4 私人样片不在内置资源中。

P01 范围为 PhotonsPanorama 的选择序列化、加载、两份资源和相应测试。回退会恢复运行时分析。T01 以本版 60XL 资源为例。原始白板的实拍验证参见[机械遮挡记录](../lcc-overlap-edges/README.md)。

本次 Release 构建 PhotonsPanorama 成功。初次直接运行的 XCTest 内嵌了旧资源，四项资源断言失败。使用本次构建的资源并提供两份旧安装夹具后，LCCProfileTests、LCCBundledEdgeTests、LCCOverlapEdgeTests 共 13 项通过，1 项显式重建夹具跳过，0 项失败。覆盖两份旧工厂文件升级、已编辑的文件保留以及保存和现场识别的选择完全一致。

## LCC-T01 · 三页 60XL 实测教程

依赖 P01（`eac58079`）。共用视图位于 PhotonsWorkspaceUI，英文和简体中文文案位于 PhotonsLocalization。教程读取随包 60XL 工厂资源，按 Y 从上到下、X 从左到右排列 12 张白板缩略图。第二页的两张图使用同一坐标与比例，按键依次放入 (0,0)、(−25,+45)、(+25,0) mm 三帧。第三页同时显示全部 12 个画框。亮度按绿通道相对光轴的 EV 绘制，红移为 Bayer R/G 相对光轴的变化。图例标出显示范围；文件大小读自实际资源字节数。

本次 Mac Release 测试 `swift test -c release --filter LCCCreationTutorialTests` 2 项通过。iPad Pro 11 英寸 M5 模拟器编译成功。Mac 将共用视图装入窗口，以实际回车键依次走完六个画面状态，核对三页中文截图并验证结束回调。此提交提供教程内容，T02 负责创建入口。

## LCC-T02 · 每次进入创建界面弹出教程

依赖 T01（`ba7c47d3`）。Mac 的配置创建窗口显示独立教程表单，iPad 在成功打开所选白板的创建表单时显示同一个教程。跳过和完成都回到当前表单，每次重新打开都从第一页开始。Mac 可用 Esc 跳过或回车逐步前进。

本次在 iPad Pro 11 英寸（M5）模拟器从设置进入创建界面，跳过第二页、关闭并重新进入，核实从第一页重新开始。第二页的画框数依次为 0、1、2、3，第三页为 12，完成后返回表单。Xcode UI 用例 `testLensCreationGuideReopensAfterSkipAndShowsAllFrames` 1 项通过。实体 iPad 未实测。入口与测试分布在 PhotonsUI、PhotonsMobile、PhotonsUITests 和 iPad UI 测试中。

Mac Release 执行 `swift test -c release --filter 'LCCCreationWindowTests|LCCCreationTutorialTests|LCCBundledEdgeTests'`，5 项通过，0 项跳过，0 项失败。真实 NSWindow 测试使用 Esc 跳过，关闭创建窗口，重新打开后用回车完成全部六个画面状态，确认底层创建表单仍可用。P01 的常规 SwiftPM 回归在重新复制工厂资源后也通过（13 通过、1 项显式生成夹具跳过）。T02 可单独回退。其提交可由 `git log -1 --grep='^LCC-T02 '` 定位。本次交付目标为 GitHub 分支。
