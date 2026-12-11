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
