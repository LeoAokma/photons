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

## WB-SCALE

Mac 原先把整个 800–14,000 K 按倒色温均分，3000–7000 K 只占 16.2% 行程；iPad 原先等距分配开尔文，同一区间占 30.3%。两端现在都先转换成 mired（百万分之一倒数开尔文），再以 5000 K 为中心对两端平滑压缩。公式为 `asinh((10⁶/T − 200)/25)`，在两端归一化，逆变换使用 sinh。该映射借用了摄影白平衡对黑体轨迹的倒色温近似，5000 K 中心和 25 mired 宽度是为操作手感选择的参数。

3000 / 5000 / 7000 K 分别位于 30.4% / 65.4% / 88.6%，常用区间共占 58.2%。沿用原有 800–14,000 K 范围和桌面倒色温取整；iPad 拖动也使用同一取整方式。数值框、历史与文档仍以 K 表示。该项是本仓库实现，可单独回退。

用 swiftc 直接编译共享映射，检查了 800 至 14,000 K 的全部 13,201 个整数值，严格单调，最大往返误差 2.37 × 10⁻¹¹ K。iPad 模拟器的 IPadUITests.testDoubleTapExposureTrackAndTitleResetOnlyExposureAndUndoRestoresIt 通过，实际拖到 30% 后核对数值框约 3000 K，再验证编辑和撤销曝光均保留色温。未在实体屏幕上做主观察者颜色匹配实验。物理量定义见 [CIE 色温与倒色温](https://cie.co.at/eilv/231)。

## UPSTREAM-AUDIT

11 月 29 日重新运行 `git fetch upstream --prune`。上次检查点 37d901bf 到源仓库 main 57613c60 共 220 个提交（含合并）。逐项对照非合并日志、最终文件差异以及本仓库实际入口。上游只有 Mac；fork 有自己的 iPad 界面、分页预览、目录和全景工作区。移植采用源仓库最终生效的行为，核对本地化和两端实际调用点。[源仓库比较](https://github.com/chemharuka/photons/compare/37d901bf...57613c60)

独立追踪项按本地接入点分为 UP-GMW（显影降噪）、UP-MODEL（RAW 模型降噪）、UP-COLOR（自动色彩）、UP-CROP（变换的自动裁切）、UP-GUIDES（引导线重置交互）、UP-GEOMETRY（旋转后透视与引导线）和对照功能检查。UP-GMW 与 UP-MODEL 是不同路径。其余审计结果在结尾登记。该审计不改运行时行为。

补充实拍验证已用四张原片完整写出 631,999,531 字节 DNG。重新打开测得 18,544 × 12,724，嵌入的初始裁切与配准阶段一致。

## UP-GMW

源仓库 #566-A 的 9c071c58、6a97ccf4、b73a4aba、c5cdf1bf、077a7f2e、582b02a0、3b04d1f4，采用 57613c60 最终的联合色度权重和 0/0 默认值。PhotonsCore 的 EditModel、RenderGraph、PostDenoise 以及 iPad 缓存标识接入两端已有的「去噪／去彩噪」。线性域多尺度 Wiener 滤波位于曲线前，局部预览取整幅降噪结果的对应裁切。旧文档零强度继续跳过，已调降噪的预览使用新指纹。回退应一起恢复模型键、渲染和缓存。

Mac Release 直接运行 PostDenoise566Tests 10/10、DetailDenoiseTests 6/6、DetailFXTests 12/12。合成平坦区高频标准差从 6.025 降到 2.499，阶跃边宽 0.83 到 0.81 像素；色度测试两轴低频色彩都保留 99.8%。iPad 模拟器在亮度 50、色度 35 下验证旋转、裁切、放大窗口与整幅像素一致。超出 Metal 整幅纹理能力的放大窗口沿用上游降级路径。

## UP-MODEL

合入 7e26469e、5c10085a、a227741f、a386ce39 的 RAW 模型降噪。Mac 模型降噪工具使用当前马赛克的实测噪声曲线和阴影／高光权重，低信号但有连贯细节处适当保留原始纹理。Ansel 引擎来源 f0667cd、NonlocalMatchFilter 来源 28c956c。保留 fork 子进程安全书签、原有 DNG 写入和显式 classic 模式。宿主和两个引擎协议须一起回退，与 UP-GMW 的照片编辑滑块独立。

独立 Ansel 噪声测量／细节门测试 20/20；宿主 NLMF 测试 10/10，Ansel 参数测试 4 通过、1 个外部 Leica 专项跳过。在 M5 Pro GPU 上用原有模型实际处理仓库中的 2094 × 1774 Bayer DNG，输出 4,393,236 字节，测得混合强度 0.70，细节门 0.35。未用实体 iPad 执行 Mac 模型子进程。

## UP-COLOR

上游 779abcf5、3462fb26、602ae8b6（#511／#518）移植到 Mac 和 iPad 共用的自动色彩按钮。测量前把饱和度和自然饱和度归零，再按图像求解；沿用肤色和通道裁剪保护，自动值的上限为自然饱和度 15、饱和度 8。此前已手动增加饱和度的照片也能重新计算。涉及 AutoColor、AutoLightMeasure 和两端共享的调用路径，独立于降噪。

用同一算法源码单独编译 452／498／511 三组 XCTest 共 28 通过、1 个外部样片跳过。iPad 模拟器从负饱和度及高饱和度重新求解并重复应用，两次得到同一文档，曝光不变。

## UP-CROP

源仓库 f62ae409 和 9dc66bf3（#520、#522）的精确最大矩形求解接入两端已有的「自动裁切」。旋转及透视后按有效四边形计算；有比例锁时用实际转正后的像素画幅求解。该功能操作普通照片的变换草稿，与 PANO-COVERAGE 的拼接遮罩独立。保留旧求解器作为无比例限制时的数值退路。

使用这次实现源码运行 AutoCropSolver489Tests、MaxInscribedRect520Tests、MaxInscribedRectAspect522Tests 共 10/10。包含穷举对照、旋转后非方形图片的锁定比例以及重复执行。Mac 与 iPad 共用 GeometryGroup.autoCropped。回退不会修改已保存的裁切框。

## UP-GUIDES

移植 07cacd2c（#508）。Mac 变换面板双击「引导线」可在同一个撤销步骤清空引导线和水平／垂直透视；剪切、宽高比、原有单击与单独清线按钮保持各自功能。涉及 CropToolController、TransformPanel、中英文词条。回退仅移除该交互。iPad 上没有相同的画线面板。

以当前 Release 的 PhotonsUI 对象运行 GuideLines508Tests 5/5，通过真实单击及双击、一次撤销、已有裁切草稿和空操作验证。

## UP-GEOMETRY

合入 57681da7（#545）的顺逆时针透视轴符号修正，变换草稿、文档和绘制的引导线随镜像／旋转一起更新。共用 PhotonsCore 的重映射，桌面保留原有草稿和撤销入口。使用本次 Release 的对象运行 GeometryRemap489Tests 9/9、GeometryOrder545Tests 8/8，覆盖可见四角、裁切、蒙版、翻转和菜单入口。单轴剪切在四分之一转后无法用同一个单轴参数精确表示，仍沿用模型既有约定。独立于引导线复位，回退只影响随后执行的重映射。

后续桌面行为按 UP-COMPARE（对比分屏保留几何）、UP-ORIGINAL（原图状态提示）、UP-WB-MENU（手动白平衡选择）分别验收。

## UP-COMPARE

移植 746e44cb（#546）。桌面前后分屏的两侧使用同一裁切、旋转和透视坐标，左／上侧清零显影参数，单独显示原图仍可查看完整解码画面。涉及 LoupeController、BeforeAfter、RenderGraph；与 UP-GEOMETRY 可独立回退。以仓库 hdr-bracket-b.dng 与合成图运行 Release 的 BeforeAfterTests、BeforeAfterUITests、CompareOriginalKeepsGeometry546Tests，17/17。旧测试的十个固定画布像素有四个落在两侧相同的留白；现从实际图片内部取十个位置，保留原来的差异数量阈值，并校验两种分屏方向。

用户确认采用上游已经更新的解码方式。新增 UP-RAW（#554／555／559／561），包括解码版本选择、图库偏好、保留旧文档手动选择、降噪 DNG 的经典解码及预览／导出一致性。桌面 1920／整幅二选一预览与解码版本是两个独立需求。验证时发现旧 iPad 测试仍要求 43XL 的备注非空；a7af2588 已按要求删除这条备注，另按 QA-PROFILE 校验实际内置文件与回读元数据。

## UP-ORIGINAL

85ac2737、e9635ea3（#547）。Mac 显示原图时在原有画布状态条中增加「修改前／Before」；进入变换会关闭原图，离开后可再次切换。维持原有状态条尺寸规范及按钮样式。涉及 LoupeStatusChip、LoupeController、菜单及双语资源。Mac Release 的 OriginalBadge547Tests 在中、英文各 2/2，实际检查控件文字、间距、菜单状态和快捷键入口，可独立回退。

## UP-WB-MENU

合入 e4312202（#568）：桌面手调色温／色调即标记「自定义」，直接选自定义保留当前数值，两张照片各自按文档重新显示。保留原照设置、含相同数值的菜单预设以及 WB-SCALE 的滑块行程。InspectorView 与新中英提示；无数据格式变更，可独立回退。本次 Release 运行 WhiteBalancePresetCustom568Tests 共 6/6。

## QA-PROFILE

iPad 全部 47 个引擎测试初次运行，42 通过、4 个外部样片跳过、1 项旧断言失败，另有 1 项 UI 测试通过。旧测试要求 43XL 的备注非空，和 a7af2588 的产品数据冲突。改为比较安装文件与详情读回的实际备注，并校验机身、名称、拍摄数和覆盖区域。仅改测试，不写标定文件。iPad 模拟器单项重跑通过。WB-SCALE 对应 Mac Release 套件另已复验 8/8。

## UP-RAW

来源 d74f7ae7、24c6e90a、ddefd0c2、b099ac73、d776d932、c59f4fb9、a5ec69c2、44ce6670（#554／555／559／561）。底层沿用 Apple CIRAWFilter。通用设置增加「自动／优先 v9／优先 v8」，RAW 编辑面板可逐张指定。自动按等效 ISO 选择，全画幅基准 800，非全画幅以实际 ISO × 裁切系数² 比较；向具体文件的滤镜写入候选并读回。按上游规则，文件名含 denoise 的素材优先经典解码；改名会影响识别。Mac 打开、编辑、导出、缩略图、CLI 与 iPad 预览／导出均使用新策略。旧文档的普通 RAW 手选仍按所选版本族处理，自动解析不增加撤销历史。各端的设置分别保存在本机；不批量改写图库。

本地适配保留桌面既有分级预览、设置及按钮形状。保留 fork 的稀疏复制语义：复制只改曝光的照片不会覆盖另一张的解码选择。iPad 缓存区分偏好，面板显示实际版本。在 iPad 模拟器发现某个合成 CFA DNG 允许选 v9 却返回空图像，自动模式现在用该文件提供的经典解码重新开发；手动指定与专用测量保持各自原有入口。

Mac Release 运行七组解码、旧文档和快照测试共 60/60，另用 ExportDecoderSelectionTests 2/2 校验两条导出入口及真实像素差异。对同一份仓库 Leica SL3 DNG 的正常文件名和带 denoised 的副本，在优先 v9 时读到 9 和 8，带标记的库内首帧键与像素版本相同。iPad 引擎 48 项中 44 通过、4 个可选外部样片跳过，另 1 项界面测试通过。设备、RAW 格式、系统实际支持的版本和 v9 耗时各异；未在实体 iPad 上验证。本项涉及 PhotonsCore、PhotonsCatalog、两端 UI、CLI 及渲染缓存，回退时应整体回退。

## 上游取舍

本次引入的功能覆盖显影与模型降噪、自动色彩、几何与裁切、前后对照、白平衡菜单、RAW 解码。截止点为 57613c60。上游曾恢复窄带织纹的 #562 后来被 319baa13 撤销，临时的降噪默认 50 也已回到 0。#553 的旧降噪实现已被 #566-A 替代。沿用本地按钮造型、滑块配色和桌面预览阶梯。没有合并上游 #571 的 1920／整幅切换，或整套替换本地图库／后台任务系统。

本次未移植的独立工作包括上游批量降噪队列及其菜单、降噪堆叠元数据联动（#512／#567）、缩略图后台调度与目录数据库并行化；这些分别涉及任务管理、资料库写入与预览架构。这里登记移植范围，以便下次继续比对。

## 最终验证与本地版本

- Mac 使用中文界面、仓库 Leica SL3 DNG 运行 Release 综合定向验收，235 通过、5 项跳过、0 失败。跳过项包括纽约样片开关、两项 Boston 工作流、自动色彩校准集和一项局部细节金图。随后提供实际纽约原片单独运行覆盖测试通过。导出的解码像素及两个导出入口另 2/2，桌面全景后台导出目标选择 1/1。
- iPad 模拟器完整引擎通过 44 项、4 个可选外部 RAW 用例跳过；真实界面拖动色温等 1/1。最终检查器改动后再编译并复测 RAW 偏好及缓存 1/1。未在实体 iPad 上安装。
- 按代码提交 8065f272 组装本地 Photons Studio 0.3.5（本地 build 13）。七份 LCC 标定逐字节与仓库一致。降噪子程序与新构建一致，实际能力含 look-nlmf 和 detail-gate，全景 worker 已打包，严格深签名校验成功。新进程以独立验证库启动，窗口标题为「Photons — Coverage」。库中只有本次生成的 B0001168_pano.dng，原始尺寸 18544 × 12724，导入后历史游标为 2。
- 本地产物在 `local/out/studio-035-workspace-20261129/Mac/Photons Studio.app`，完整实拍 DNG、验证库及测试日志在 `local/workspace-1129/`。本地启动与先前的 build 12 是两个进程。本次没有推送 Git，也没有上传此开发版至 TestFlight。

## 提交索引

| 追踪编号 | 本地提交 | 用途 |
| --- | --- | --- |
| PANO-PROGRESS | `867b21a0` | 实时全景导出进度 |
| PANO-COVERAGE | `47fe6647` | 覆盖提示与可撤销的全幅裁切 |
| WB-SCALE | `93859870` | 两端的非线性色温滑块 |
| UPSTREAM-AUDIT | `a48e8442` | 记录源仓库范围与依赖 |
| UP-GMW | `d96e1ad9` | 显影亮度与色度降噪 |
| UP-MODEL | `7b28cc25` | RAW 模型降噪的噪声估计与细节保护 |
| UP-COLOR | `5ee951df` | 自动色彩从中性饱和度求解 |
| UP-CROP | `7ab38791` | 带比例约束的最大有效裁切 |
| UP-GUIDES | `da0b2c05` | 双击重置引导线与透视 |
| UP-GEOMETRY | `a16bbb25` | 旋转／镜像后的透视与引导线 |
| UP-COMPARE | `dc0b5f11` | 前后对照两侧几何对齐 |
| UP-ORIGINAL | `e2d1feda` | 原图状态提示与变换互斥 |
| UP-WB-MENU | `1e3d3631` | 白平衡菜单记录手动选择 |
| QA-PROFILE | `31d02361` | 校验标定详情实际可为空的备注 |
| UP-RAW | `8065f272` | Mac、iPad、CLI 的 RAW 版本选择与真实读回 |
| QA-LOCAL | 本节所在提交 | 两端复验、打包、签名与窗口核实，可用 `git log -1 --grep='^Record final panorama and RAW verification'` 定位 |
