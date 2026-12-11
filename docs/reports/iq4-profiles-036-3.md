# Photons Studio 0.3.6（3）本地构建

| 编号 | 可独立验收的改动 | 依赖 |
| --- | --- | --- |
| IQ4-90N | 两端安装 90N f/11，并能升级先前导入的原件 | build 2 的配置安装器 |
| IQ4-120N | 两端安装 120N f/11，与 CFV 100C 版共存 | 共用安装器 |
| TF0363-BUILD | Mac 与 iPad 编译 0.3.6（3） | 两份配置 |
| LOCAL-0363 | 打开 Mac 新版并清理旧本地应用 | TF0363-BUILD |

## IQ4-90N

来源为用户提供的 APO-Digitar 90N 5440.photonslcc，原件 SHA-256 为 `64ba105c7d3c18f6a8e1684c82d06889db51f129a5d8cd4fbb1549c9b6f4b70c`。依用户确认，仅补写 f/11。以产品编解码器比对整个结构，除光圈外其他字段均与原件相等。保留原名称、UUID、25 张横幅白板的实测网格和缩略图。IQ4 150MP，Alpa 12 Plus，53.4 × 40 mm，ISO 100。横纵移轴各为 −20、−10、0、10、20 mm，25 个组合均有白板。

PhotonsPanorama 的 Profiles 资源和 LCCProfileStore 共用安装入口。原件与重新编码的导入副本按解码内容摘要识别，编辑过的配置保留。Release 构建 PhotonsPanoramaTests 后用 xctest 运行 testBuiltInOrientationAndDimCorners 和 testPreviouslyImportedIQ4CalibrationsUpgradeOnlyWhenUnedited，2 项通过，无跳过。使用原始 IQ4 文件检查导入升级。没有这枚镜头的独立场景 RAW 做视觉验证。回退本项影响之后的内置安装，已在用户库中安装的文件仍保留。提交可用 `git log -1 --grep='^IQ4-90N '` 定位。

## IQ4-120N

用户提供的 APO-Digitar 120N 5440.photonslcc 已记录 f/11。新增资源与原文件逐字节一致，SHA-256 为 `654be4fe5370d4a2c8df602b3c4c93ef50e5cd4d478420bc001f6d352ebf7042`。相机、机身、感光度、尺寸及 25 个实测位置同 90N。IQ4 120N 沿用自己的 UUID，与已有 CFV 100C 120N 分开安装。两端共用目录现有 11 份配置。

涉及共享安装器、Profiles 资源和 LCCProfileTests。沿用 IQ4-90N（`fff27afd`）后的目录断言，无其他运行时依赖。cmp 比对通过。Release 测试构建完成，xctest 跑内置安装、重装保留用户编辑、旧 IQ4 导入升级，共 3 项通过，无跳过。未用独立 120N 场景照片做视觉验证。回退本项仅影响后续的内置安装。提交可用 `git log -1 --grep='^IQ4-120N '` 定位。

## TF0363-BUILD

依赖 IQ4-90N（`fff27afd`）和 IQ4-120N（`a786e70e`）。Mac 的 scripts/App-Info.plist 和 iPad 的 Debug、Release 构建号递增到 3，市场版本仍为 0.3.6。两份工程设置通过 plutil，打包脚本 test_testflight.py 的 10 项测试通过，无跳过。本轮目标为本地 build。应用构建、启动、清理的实际结果记在 LOCAL-0363。回退构建号需要同步两端。提交可用 `git log -1 --grep='^TF0363-BUILD '` 定位。

## build 2 差异核对

以 Mac 与 iPad 实际归档源码 `101bfc7e` 为基准。至本次开发开始时的 `795baf32`，唯一文件差异为 build 2 的上传与分发报告。白平衡修复（`d6d0e17f`）、Mac 预览黑块修复（`413da456`）、IQ4 的 43XL/60XL（`8e2673ef`）均在 build 2 中。全景的行列约束、窄重叠配准和手动摆位（`b4680fe8`、`634729f1`、`c53329bb`）也都是祖先提交。此次增加的 IQ4 90N、120N 是 fork 上相对 build 2 的两项新产品内容。

12 月 11 日刷新远端后，13 个其他本地开发分支和全部 origin 跟踪分支均为 build 2 的祖先。9 个工作区中只有旧 Deghost 工作区有一处未提交的 iPad Package.resolved 差异，多锁定远程 nonlocal-matchfilter-swift 1.0.0。当前工程使用 Vendor 中的本地依赖。旧锁文件不属于待发布的功能。

原项目上游 `chemharuka/photons:main@ef8409b3` 是另一条主线。已核对的上游独立改动包括直方图按绝对比例并让稀疏柱可见（#598、605、606），多选粘贴后即时刷新各张照片的缩略图（#604），修复画笔落点、指示环和已有点显示稳定性（#610–612）。这些编号来自上游提交标题。build 2 和本地 build 3 未移植这些版本的实现。历史上已选择性移植的上游功能见 upstream-photo-adjustments-035.md。两线分歧的提交数包含合并、文档和已有移植，不能当作遗漏功能数。

## LOCAL-0363

构建源码为 TF0363-BUILD（`576a8d3b`），依赖两份标定。Mac 用 swift build -c release 和 scripts/bundle-app.sh release 生成本地应用，校验 ad-hoc 签名、版本、Git 标记和所有 11 份实测配置后启动。通过 NSWorkspace 确认运行路径为当前用户 Applications 目录下的 Photons Studio 0.3.6 (3) Local.app，已完成启动并有可见窗口。iPad 用 Photons iPad Preview scheme、Studio.xcconfig 和 Release 配置成功归档到 .build/testflight-036-3/Photons-Studio-iPad-0.3.6-3.xcarchive。通过分发签名、描述文件、可执行文件与 dSYM UUID 和 11 份标定的 SHA-256 检查。两个平台所含的配置与源码逐一一致。两份新增文件共有 100 个原始和渲染网格，数值有限，两个坐标轴均按序。

另跑 PanoramaAxisBindingTests、PanoramaPlacementTests、PanoramaProvenanceTests、PanoramaBodyTests 和 LCCCrossBodyTests，30 项通过、0 失败、0 跳过。包括纽约实拍序列。iPad 验证到本地归档，未在设备安装。本次按要求仅提供本地构建。

新版启动后，对用户 Applications 中的 5 份旧本地开发版逐一检查签名、应用标识符和源码祖先关系。旧 build 2 正常退出后，将 0.3.5 的 3 份副本和 0.3.6（1、2）的 2 份副本移到 macOS 废纸篓。可从废纸篓放回。归档与 dSYM 仍在各自的 .build/testflight-* 目录。系统 Applications 中由 TestFlight 管理的版本和摄影者的原件均保留。

代码分支为 LeoAokma/photons 的 codex/036-iq4-lcc-panorama，草稿 PR 提交到 [chemharuka/photons #7](https://github.com/chemharuka/photons/pull/7)。GitHub 显示该 PR 需要解决冲突。对上游 ef8409b3 的本地合并预演列出 125 个冲突文件，包括目录、显影、界面、测试和供应商代码。PR 留存完整 fork 历史；实测结果对应 576a8d3b。交付记录以 `git log -1 --grep='^LOCAL-0363 '` 定位。
