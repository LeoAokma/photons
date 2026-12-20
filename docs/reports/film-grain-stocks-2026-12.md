# 双端胶片模拟与本地更新

FG-01 独立清理旧颗粒。FG-ENC 负责仓库密文和构建恢复，FG-02 Portra 800 与 FG-06 Gold 200 依赖它。FG-03 检查 Pro Image 100，FG-04、FG-05 分别核对 Kodacolor 100 和 200。FG-R 独立核查反转片。FG-LOCAL 在功能验收后进行本机替换。记录按提交标题可逐项检索。

## FG-01 在 Mac 和 iPad 仅保留胶片模拟颗粒

移除 DevelopControls、InspectorView、MobileInspector、复制清单中的数量、大小、粗糙度和种子。效果保留去雾。旧文档四个值保留以便往返，退出实际渲染、缩略图参数、快照和 XMP 导出。旧预设不会叠加第二层颗粒。已离线的旧缓存要等原片可用才能重绘。

基于 ef88a9fb，保留 2792f607 后引入的胶片流程。本仓库原创，无外部移植、PR 或 issue。单独回退会重新启用旧值。

本轮用 small-rggb.dng 和中文运行 swift test --disable-automatic-resolution --filter 的 Effects、CopySheet、Panel、Film、Preset、XMP、缓存和兼容性等定向测试，界面 56、导出 22、核心 85、图库 13 共 176 项通过，含无缓存渲染及跨版本预设检查。xcodebuild test 在 iPad Pro 11 英寸 M5 模拟器通过 3 项，包括旧颗粒不渲染、胶片预设和图库往返。未测真机与全量套件。

首轮发现旧颗粒仍参与缩略图键，已更正并验证。另有 ThumbFingerprintScope405Tests 的中性、裁切、去雾 3 条硬编码摘要断言失败。在变更前的 Release 测试产物上用 xcrun xctest 复查，三条均得到与本轮相同的实际值和失败结果。保留原断言，未计入以上通过数。

## FG-ENC 将胶片源表改为分片种加密存储并隔离本机密钥

原来的密文只在应用签名前生成。新增 scripts/package-film-data.sh 的 seal-inputs、restore-inputs 和 verify-inputs。Resources/FilmVault 逐片种保存认证密文，原表退出 Git 索引但保留在本机。FilmStock 统一声明构建及运行清单。密钥在仓库外按 0600 保存，打包独立产生应用密钥。README 记录新检出目录的恢复方法。

基于 cdb32588、7ff77ad7、6b086fc7 的本仓库封装逻辑，与 FG-01 ffab8dc2 独立。无外部移植、PR 或 issue。后续片种依赖此步，回退前备份密钥及本地表，并先撤回依赖它的片种。

本次三条命令分别验证 22 份源表，另在临时空目录还原并 diff -rq 对照一致。损坏包、已有不同内容均被拒绝。既有本地应用经 verify 核验。swift test --filter 的 FilmResourcePackTests 和全片种色块共 5 项通过，xcodebuild test 在 iPad M5 模拟器 3 项通过。未跑全量或物理设备。

旧版 22 张表及历史版本已经在公开分支出现过，不能撤销既往公开。新密钥不随仓库或应用分发，丢失时须恢复备份或从原始数据重新生成。内测包沿用离线自动启用方式，应用持有读取自身数据所需的材料，不能保证拿到应用的人无法读取内容。

## FG-02 为 Mac 与 iPad 新增 Kodak Portra 800 显色和空间响应

在 FilmStock 中将 Portra 800 放在 400 后，两端菜单、存档和 ISO 800 颗粒共用该定义。根据 [柯达 E-4040 第 4–5 页](https://kodakprofessional.com/sites/default/files/2025-07/e4040.pdf#page=4) 的日光 EI 800 标准 C-41 特性、光谱感度、染料密度与 MTF 曲线生成 97³ 色表和 592 个滤波器。未混入增感冲洗曲线。FilmResourcePack 与打包脚本只批准本次完整数据摘要。资源仅提交 Portra800.pfp。

依赖 FG-ENC 8ef1fc71。数据沿用本地 FilmLab-Python 1.0 的光谱与频响模型，外部目录无 Git 元数据。spectral.py 的 SHA-256 前缀为 eacbde164b3d，mtf.py 为 65b394ec599d。未移植代码，无外部 PR 或 issue。提取与复算脚本留在本机 local/film-extend-1219。

本次重复生成两表逐字节一致。scripts/package-film-data.sh verify-inputs 核对 24 份。swift test --filter 的 FilmRenderTests、FilmSettingsTests、FilmMTFTests、FilmInspectorTests、FilmResourcePackTests 共 36 项通过，含 ISO 800 颗粒能量、中心系数和色块。xcodebuild test 的 iPad M5 胶片 4 项通过，含打包资源实际出图。

原厂为复合染料曲线，按现有模型估算分层，最高实测频率以上沿用末值。未做扫描仪或实拍色度标定。后续片种更新整包摘要，回退需先还原与清单对应的摘要。

## FG-03 至 FG-05 核实 Pro Image 与两款 Kodacolor 的可用数据

FG-03 已有 Kodak Pro Image 100。FilmLab-Python 的数据目录、FilmStock.proImage100、ProImage100.pfp 一致，Mac FilmInspector 与 iPad MobileInspector 遍历同一清单。本轮 FG-02 eda975cf 的全片种色块和频响可用性测试均已通过。保留单一条目与现有无 MTF 提示。

FG-04 [Kodacolor 100](https://www.kodak.com/en/still-film/product/consumer/kodacolor-100-film/) 与 FG-05 [Kodacolor 200](https://www.kodak.com/en/still-film/product/consumer/kodacolor-200-film/) 是现行独立商品。核对原厂产品页、公开技术资料和本地 FilmLab-Python 数据，尚未找到对应特性、光谱感度及染料密度曲线。按有资料才添加的要求暂不建条目，未借用其他片种响应。

本次只更新资料核查记录，无功能依赖，未另跑应用测试，也没有外部代码移植、PR 或 issue。后续若得到原厂资料或可校准测量样本，可以重新评估。回退不影响构建。

## FG-06 在 Mac 和 iPad 加入 Kodak Gold 200 并标明缺少空间频率数据

根据 [柯达 E-7022 第 4 页](https://www.kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/E7022%20Gold%20tech%20sheet.pdf#page=4) 的日光特性、光谱感度和复合染料密度曲线生成 Gold200.pfp。FilmStock 在 Pro Image 后列出 Gold，启用显色、曝光基准、画幅和 ISO 200 颗粒，缺少原厂 MTF 时自动关闭对应开关并显示说明。更新 FilmResourcePack 的完整清单摘要。

依赖 FG-ENC 8ef1fc71 和 FG-02 eda975cf 的清单与打包测试。生成沿用同一份 FilmLab-Python 1.0 光谱模型，无其他代码移植、PR 或 issue。未对照实拍做色度标定。回退时需同时恢复资源摘要与清单。

本次重算 97³ 表逐字节一致，scripts/package-film-data.sh verify-inputs 通过 25 份。原有 22 份与 ef88a9fb 的 Git 对象逐字节一致。swift test --filter 的 FilmRenderTests、FilmSettingsTests、FilmMTFTests、FilmInspectorTests、FilmResourcePackTests 共 36 项通过。xcodebuild test 在 iPad M5 模拟器通过 4 项，含两款新片种实际出图、旧颗粒停用和预设复制。未测物理设备。

## FG-R 用透射色块锁定 E100、Provia 与 Velvia 的反转片路径

本地 FilmLab-Python 的 Emulsion 将 E100、RDPIII、RVP50 设为反转片，按 Status A 拟合，D50 下积分透射光。32 组输入去掉负片扫描分色矩阵后结果逐项不变。参考 [Kodak E100](https://kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/e4000_ektachrome_100.pdf#page=3)、[Fujifilm Provia 100F](https://asset.fujifilm.com/www/us/files/2025-06/76ccbf624f1b5db023c093c94917708f/films_provia-100f_datasheet_01.pdf#page=6)、[Fujifilm Velvia 50](https://asset.fujifilm.com/www/tw/files/2026-02/255fa811e5092bf80d09edaeefa257b8/films_velvia-50_datasheet_01.pdf#page=8)。

原模型的中灰逐通道校准只锁定 18% 灰，其他亮度仍可偏色。线性 72% 灰在 Velvia 上约为 219 / 228 / 229。线性蓝色色块 0.11 / 0.21 / 0.55 直接转 sRGB 约为 93 / 126 / 196，Provia 对应 86 / 125 / 167。两种现象在原模型可复现，尚未确认实拍照片的具体原因。保留原显色。

本次原版 scripts/generate-film-tables.py 与 generate-film-mtf.py 的 --check 通过 12 份色表与 10 份频响，含三款反转片。单独探针比较每片 23 个色块，开关 MTF 的最大通道误差均小于 0.30 个 8 位色阶。swift test --filter FilmRenderTests/testReversalStocksMatchFilmLabTransmissionWithAndWithoutMTF 在 Mac Metal 上通过，覆盖中灰、亮灰、蓝色与两种频响状态。

仅新增共享核心测试，无其他实现依赖，未移植外部代码或 PR。回退只影响测试。上述验证衡量与模型的一致性，未对照实拍反转片或投影做校准。

## FG-ENCb 将私有构建密钥权限与双端应用资源权限分开

FG-ENC 8ef1fc71 的 umask 077 也作用于签名前的应用副本，可能影响跨用户安装后的读取。scripts/package-film-data.sh 只在私有构建输入操作中限制到当前用户，应用资源沿用打包前的常规可读权限。仓库构建密钥与应用票据相互独立。

本轮 bash -n 和 verify-inputs 通过。在外层 umask 077 环境下分别用 macOS 和 iPad 目录结构运行 beta 与 verify，两份应用的 25 份表逐一通过，包与票据权限均为 0644，仓库密钥仍为 0600。未做跨用户或商店安装测试。

依赖 FG-ENC 8ef1fc71，本仓库原创，无外部移植、PR 或 issue。回退将恢复对应用资源的额外限制。

## FG-ENCc 修复增量打包继承旧应用资源权限

FG-ENCb 577f350c 在全新目录内可用，但 iPad 模拟器增量构建的已存在密文会在原子替换时保留旧的 0600。scripts/film-pack/main.swift 在写完两份应用资源后显式设置 0644。不更改构建密钥或运行时代码。

本次先将两种模拟目录的既有文件设为 0600，再执行 beta 及 verify，25 份表和权限都符合预期。真实 Xcode 增量构建中复查 iPad 主应用包和票据均为 0644，xcodebuild test 在 M5 模拟器定向 4 项通过。本机全新构建的 Mac 已是相同权限，复查签名和 25 份表通过。未测物理设备。

本仓库原创，无外部移植、PR 或 issue。回退后已存在的旧权限可能在增量打包中保留。

## 提交索引

| 编号 | 提交 | 用途 |
| --- | --- | --- |
| FG-01 | ffab8dc2 | 仅在胶片模拟中产生颗粒 |
| FG-ENC | 8ef1fc71 | 仓库分片种保存密文 |
| FG-02 | eda975cf | Portra 800 |
| FG-03 至 FG-05 | b2e6cfec | Pro Image 和 Kodacolor 资料核查 |
| FG-06 | 722aeff0 | Gold 200 |
| FG-R | 2cf2db4e | 反转片色块验证 |
| FG-ENCb | 577f350c | 构建密钥和应用资源权限隔离 |
| FG-ENCc | 30258d1a | 增量打包修正 |
| FG-LOCAL | 本节所在提交 | 本机替换与最终验证 |

## FG-LOCAL 核验并替换本机 Mac 0.4.5（3）和记录双端回归

本机以 577f350c 的源码执行 swift build -c release --disable-automatic-resolution 和 scripts/bundle-app.sh release，保留 0.4.5（3）及原有的免订阅导出标记。正常退出后替换并重新启动 ~/Applications/Photons Studio 0.4.5 (3) Local.app。签名、二进制 UUID、4 个助手、11 个 LCC、25 份胶片表以及运行路径核验通过。原 ce49bc3 版在 local/film-extend-1219/previous/ 同名包内。回退时先退出应用再恢复旧包，回退本报告不会改变安装状态。

依赖 FG-01、FG-ENC、FG-02、FG-06 与 FG-ENCb。FG-ENCc 是打包脚本修正，应用源代码与安装版一致。没有外部移植、PR 或 issue。

本轮 xcrun xctest 复测核心 88、导出 22、界面 56、图库 9，共 175 项通过。使用 photonsctl render 和 small-rggb.dng 在 Debug 和 Release 各导出 17 张 JPEG。14 种胶片与无胶片的像素摘要互异，两种构建逐项相同，旧颗粒无论有无胶片均不改变结果。原有缩略图摘要断言的限制见 FG-01，本次未计入。iPad M5 模拟器 xcodebuild test 的 4 项引擎与 1 项胶片界面测试通过，增量权限修正后又运行了 4 项引擎测试。

只更新本机 Mac 和双端代码，未连接实体 iPad，未执行 iPad 发行归档、TestFlight 上传或商店发布。公开分支沿用原提交历史。本轮检查新增 Git 对象未包含构建密钥、明文色表、明文频响表或应用票据。
