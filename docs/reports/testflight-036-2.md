# Photons Studio 0.3.6（2）TestFlight

源码包含 LCC 白平衡修复 `d6d0e17f` 和 Mac 预览黑块修复 `413da456`。延续 0.3.6 版本列，以新构建号发布。本次目标为 macOS 与 iPad 向 Developer Beta、Private Beta 两组分发。

| 编号 | 验收 | 依赖 |
| --- | --- | --- |
| TF0362-VERSION | 两端默认构建号为 2 | 两项修复 |
| TF0362-MAC | Mac 分发签名归档与 Apple 上传回执 | TF0362-VERSION |
| TF0362-IPAD | iPad 分发签名归档与 Apple 上传回执 | TF0362-VERSION |
| TF0362-GROUP | 保存测试说明并向 DB、PB 分发两份构建 | 两端上传和处理 |

## TF0362-VERSION

在 Mac 的 scripts/App-Info.plist 与 iPad 的 Debug / Release target 配置中把 CFBundleVersion 从 1 递增到 2。市场版本维持 0.3.6。Mac 打包器从同一 plist 取默认值。`plutil -lint` 对项目及 plist 通过，读取 Mac 构建号为 2；打包器 test_testflight.py 的 10 项测试通过，无跳过。该项提交以 `git log -1 --grep='^TF0362-VERSION '` 定位。无外部移植或 PR。已上传的构建号无法通过回退源码重新使用。
