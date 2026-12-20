# Studio 胶片打包与 iPad 0.4.5（3）

## ENC-01 按表加密并逐字节核验胶片包

此前构建直接复制原始数据。FilmResourcePack 与 scripts/package-film-data.sh 用系统 CryptoKit 的 AES-256-GCM 给每份表分别生成随机 nonce，认证片种、类型、内容版本和密钥标识。工具只处理签名前的应用副本，核验全套数据并检查明文残留。自动启用限定于已公开的原始校准，测试票据不得提交。

依赖 原有 12 份 .film 和 10 份 .mtf。本仓库原创，未移植其他 PR 或 issue。

本次 swift build --target PhotonsCoreTests 成功，xcrun xctest 的 FilmResourcePackTests 两项通过，覆盖错钥、损坏、换表和版本稳定性。用模拟应用目录执行 package-film-data.sh beta，22 份表解密后字节一致，无明文表残留。

此步尚未接入启动和打包。内测自动启用需随包携带引导材料，不能保密已公开的数据，不适用于未来独占校准。回退前先撤销读取及打包接入。
