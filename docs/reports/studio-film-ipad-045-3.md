# Studio 胶片打包与 iPad 0.4.5（3）

## 提交索引

Studio 源码对应 `ce49bc3f`。之后的提交只记录安装及分发，不影响二进制内容。开源部分已推至 [LeoAokma/photons](https://github.com/LeoAokma/photons/tree/codex/film-simulation)，对应 [上游草稿 PR #10](https://github.com/chemharuka/photons/pull/10) 和[公开验证记录](https://github.com/LeoAokma/photons/blob/967858b85cd5b76deeaf1f3627f190159d949de3/docs/reports/film-resource-pack.md)。公开提交仅移植通用胶片实现与 Mac 打包，Studio 发行流程及 iPad 工程保留在本地。

| 追踪 | Studio | 公开分支 | 用途 |
| --- | --- | --- | --- |
| ENC-01 | `cdb32588` | [`8764f422`](https://github.com/LeoAokma/photons/commit/8764f422ec1684fbfb676dbd68562e23f98ced8c) | 按表加密并逐字节核验胶片包 |
| ENC-02 | `7ff77ad7` | [`ff9b007f`](https://github.com/LeoAokma/photons/commit/ff9b007fa7064675db4106b9a1b01e229ce18fcd) | 首次读取时自动启用内测胶片并从本机钥匙串离线复用 |
| ENC-03 | `6b086fc7` | [`967858b8`](https://github.com/LeoAokma/photons/commit/967858b85cd5b76deeaf1f3627f190159d949de3) | 在 Mac 与 iPad 签名前封装胶片并检查测试插件 |
| PAD-01 | `32cd8760` | — | 在 iPad 上编辑胶片、黑电平及曝光基准并恢复编辑历史 |
| PAD-02 | `7076e7fb` | — | 在 iPad 核对 IIQ 传感器尺寸与方向并拒绝替代 RAW 的内嵌预览 |
| PAD-03 | `542058a8` | — | iPad 按图库及构建号重建浏览预览并续做离线项目 |
| PAD-03b | `345fa2ab` | — | 编辑或撤销后阻止旧缩略图覆盖最近一次保存 |
| PAD-04 | `3badd8fa` | — | 在 iPad 单图中拖动分隔线对照原片与编辑结果 |
| REL-01a | `ce49bc3f` | — | 同步本地 Mac 和 iPad 测试包至 0.4.5（3）并限定免订阅导出 |
| REL-01b | `b01d6354` | — | 核验并替换本机 Mac 0.4.5（3），保留可回退安装包 |
| REL-01c | 本报告分发记录提交 | — | iPad TestFlight 上传及测试组核验 |

## ENC-01 按表加密并逐字节核验胶片包

此前构建直接复制原始数据。FilmResourcePack 与 scripts/package-film-data.sh 用系统 CryptoKit 的 AES-256-GCM 给每份表分别生成随机 nonce，认证片种、类型、内容版本和密钥标识。工具只处理签名前的应用副本，核验全套数据并检查明文残留。自动启用限定于已公开的原始校准，测试票据不得提交。

依赖 原有 12 份 .film 和 10 份 .mtf。本仓库原创，未移植其他 PR 或 issue。

本次 swift build --target PhotonsCoreTests 成功，xcrun xctest 的 FilmResourcePackTests 两项通过，覆盖错钥、损坏、换表和版本稳定性。用模拟应用目录执行 package-film-data.sh beta，22 份表解密后字节一致，无明文表残留。

此步尚未接入启动和打包。内测自动启用需随包携带引导材料，不能保密已公开的数据，不适用于未来独占校准。回退前先撤销读取及打包接入。

## ENC-02 首次读取时自动启用内测胶片并从本机钥匙串离线复用

FilmResources 为每个进程固定一份资源包，查找本机钥匙串，密钥轮换时用当前内测票据恢复。FilmTables 和 FilmMTF 按需认证解密，频响数据惰性缓存，显色色表仍沿用现有 Metal 纹理缓存。缺表或篡改报错，已封装的包不会降级到同名明文。未打包的开发环境照常使用原资源。

依赖 ENC-01 cdb32588。本仓库原创，未移植其他 PR 或 issue。

本次 swift build --target PhotonsCoreTests 成功。xcrun xctest 的 FilmResourcePackTests、FilmSettingsTests、FilmRenderTests 和 FilmMTFTests 共 32 项通过，内存替身覆盖首次启用、无票据重开、钥匙轮换、损坏及新校准拒绝自动授权。

此步未在设备上实测钥匙串。写入失败时内测票据仅在内存启用，下次重试。仅自动启用已公开且像素相同的表，不改变渲染缓存版本。回退须先停止加密打包。

## ENC-03 在 Mac 与 iPad 签名前封装胶片并检查测试插件

scripts/bundle-app.sh 与 iPad 工程在签名前只替换暂存资源，Mac 的 testflight.py 重新检查待签名包。Xcode 额外嵌入的集成测试插件同步使用宿主的加密数据，确保测试也走同一路径。

依赖 ENC-01 cdb32588、ENC-02 7ff77ad7。本仓库原创，未移植其他 PR 或 issue。

本次模拟 Mac 目录执行 beta 及 verify 通过，bash -n、Python AST 和 plutil -lint 通过。iPad Pro 11 英寸 M5 模拟器 testInterfaceLanguageRespectsPreferenceAndDeviceOrder 通过。首次整包扫描发现测试插件含额外明文，增加同步阶段后重跑，通过全包 22 项逐字节校验和插件 cmp，无明文表。

正式 Release 包和发行签名在 REL 步骤另验。内测引导票据随应用分发，仅限历史公开数据，避免常规资源直接取用。可先撤销本项恢复开发版资源读取。

## PAD-01 在 iPad 上编辑胶片、黑电平及曝光基准并恢复编辑历史

MobileInspector 原先缺少胶片入口。新增胶片卡和其前置黑电平调节，接入全部片种、五种画幅、曝光基准、空间频率与颗粒、整卡重置及重做。IPadEngineTests 和 IPadUITests 覆盖调节与重开。

依赖 ENC-03 6b086fc7 和已有共享胶片内核。本仓库原创，未移植其他 PR 或 issue。

本次 iPad Pro 11 英寸 M5 模拟器 xcodebuild test 的 testFilmSimulationRendersAndRoundTripsThroughTheIPadLibrary、testFilmStockCapabilitiesAndCopyingKeepLightIndependent、testFilmInspectorEnablesStockControlsAndResetsInOneUndoStep 共 3 项通过。首次界面测试点在行中间未触发开关，改点开关后复跑通过。

模拟器验证，未测试物理设备。回退后已有胶片文档仍可通过共享内核渲染。

## PAD-02 在 iPad 核对 IIQ 传感器尺寸与方向并拒绝替代 RAW 的内嵌预览

iPad 曾可能以嵌入图作为原片。IIQGeometry、MetadataReader、ImageSourceDecoder、RAWDecoder、PreviewImage、PanoramaModel 和 LCCProfileBuilder 统一方向和比例保护，导入选择器识别 IIQ，MobileEngine 隔离旧 IIQ 缓存。若系统无法提供完整 RAW，明确提示转为 DNG。

依赖 已有 IQ4-PANO 0cf87952、IQ4-ORI-02 657ac209、PAD-01 32cd8760。沿用本仓库 0cf87952 与 657ac209，无外部 PR 或 issue。

本次 M5 模拟器 xcodebuild test 的方向、JPEG 拒绝及旧缓存、DNG 元数据共 3 项通过。实拍 IQ4 读取方向 8 和 10652 × 14204，通过不支持时的错误检查，原生接片部分因系统不能解出完整 RAW 跳过。使用 Mac IIQBayer.convert 转出的同组五张 Bayer DNG，testOptionalFiveIQ4BayerDNGsRegisterAsPortraits 通过，画布 20996 × 14239，预览 1800 × 1221。Mac xcrun xctest 的竖幅 LCC 和比例保护两项通过。

iPad 依赖系统 RAW 解码器。模拟器无法直接显影这批 IQ4 IIQ，未测试物理设备。Mac 原有转换器保持独立。已清除临时模拟器副本。回退前处理 PAD-03 缓存键依赖。

## PAD-03 iPad 按图库及构建号重建浏览预览并续做离线项目

MobileEngine 在网格空闲时重建全部 320 像素预览，MobilePreviewCache 校验构建、源和编辑。切到单图或接片时释放解码图，MobileWorkspaceModel 和 View 在回到网格及前台时续做。缺片时只显示同一资产同一编辑的预览并标注已断开。保留失败待办，不修改原片和历史。

依赖 PAD-02 7076e7fb 和 IQ4-LIB-02b e6eec572 的全库枚举。参考同仓库 e6eec572 和 5099dd0e，移动端代码独立实现，无外部 PR 或 issue。

本次 M5 模拟器 xcodebuild test 定向 9 项通过，包括跨版本重建、离线恢复、编辑变更防错图、跨库隔离、写盘失败、缓存淘汰、清理、IIQ 版本和胶片历史。

iPad 导入使用本地副本，外接盘不作为长期引用。离线占位仅用于网格，不可替代原片导出。未测超大库、物理拔盘。回退不会删除原片。

## PAD-03b 编辑或撤销后阻止旧缩略图覆盖最近一次保存

编辑后原片断开或画面模式变化时，网格可能保留旧图。MobileWorkspaceModel 共用提交与撤销的刷新路径，使用每张照片的请求标识，保存后失败则清除对应的旧缩略图并保留错误，阻止过时请求回写。

依赖 PAD-03 542058a8。本仓库原创，未移植其他 PR 或 issue。

本次 M5 模拟器 xcodebuild test 通过 4 项，含新加的 testOfflineEditCannotKeepPreviousGridPixels、离线恢复、导入及历史、多选隔离。

以临时目录模拟断开，未做物理热插拔。单独回退会恢复此前的刷新竞争。

## PAD-04 在 iPad 单图中拖动分隔线对照原片与编辑结果

此前只有 LCC 对照。MobilePhotoCanvas、MobileWorkspaceModel 和 MobileWorkspaceView 为普通单图加入 A/B 和 Y 快捷键。对照保留裁切与缩放，切图、清缓存或进入接片模式时退出。隐藏高清细节时释放图像，离线占位禁用对照。

依赖 PAD-01 32cd8760、PAD-03b 345fa2ab。交互参考同仓库 dc1f4a04，移动端独立实现，无外部 PR 或 issue。

本次 M5 模拟器 xcodebuild test 的对照状态和几何、竖幅 RAW 预览、高清细节、200% 缩放拖动分隔线与切图退出共 4 项通过。

未在物理设备测试高动态范围屏幕或内存压力。本项只影响显示，单独回退不更改图库。

## REL-01a 同步本地 Mac 和 iPad 测试包至 0.4.5（3）并限定免订阅导出

iPad 上次分发仍为 0.4.4（1）。更新 iPad 工程和本地 Mac Info，PhotonsSubscriptions 与 testflight.py 仅在明确标记且版本构建相匹配时保留内测免订阅，未标记或错号仍正常检查。

依赖 ENC-03 6b086fc7 和 PAD-04 3badd8fa。本仓库原创，未移植其他 PR 或 issue。

本次 M5 模拟器 xcodebuild test 的开放导出、接片导出、TIFF、DNG、RAW 白平衡控件和导入历史共 6 项通过。Mac PhotonsSubscriptionTests、FilmInspectorTests、LibraryPreviewUpgradeTests、SourceVolumeMonitorTests 共 18 项通过。plutil 及 Python 正确、错号与无标记检查通过。

仅更新 iPad TestFlight，Mac 只本地安装。此步不代表已上传。已使用的构建号不可重复提交，回退仅针对后续包。

## REL-01b 核验并替换本机 Mac 0.4.5（3），保留可回退安装包

以 ce49bc3ff7d7cb24ab5bc8f1e1d2c237278d5787 构建本机 Release，启用匹配的 0.4.5-3 免订阅标记并完成本地签名。正常退出原程序，安装并打开 `~/Applications/Photons Studio 0.4.5 (3) Local.app`。已验证的上一版移至 `local/testflight-045-3/previous/Photons Studio 0.4.5 (2) Local.app`，不改动本地（1）或 Mac TestFlight。

依赖 REL-01a ce49bc3f。本仓库原创，未移植其他 PR 或 issue。

本次 `swift build -c release --disable-automatic-resolution` 和 `scripts/bundle-app.sh release` 成功。首次直接编译 Release 测试目标因缺少可测试性失败，另以 `-Xswiftc -enable-testing` 重编测试目标，`xcrun xctest` 选取的胶片、渲染及 IIQ 相关 38 项通过。生产构建独立完成。安装后 `codesign --verify --deep --strict`、4 个助手、11 份 LCC 摘要、`scripts/package-film-data.sh verify` 的 22 份表及二进制 UUID 均一致。实机进程路径和图库窗口均指向新版 ce49bc3，原有 340 张的图库开始重建预览，确认进度递增及“胶片曝光基准”“已断开”显示。

仅限本机签名。未逐张复查全库，未执行全量套件。回退需先退出应用并恢复上面记录的旧包，切换构建会重新触发预览更新。还原本报告不会改变安装状态。

## REL-01c 记录 iPad 0.4.5（3）上传、内测开放与外测送审

上次 iPad 测试版本为 0.4.4（1）。仅归档并上传 iPadOS 18 及以上的 0.4.5（3），在内置浏览器为 [iPad TestFlight 构建](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/ios/9c222c7d-27d5-4465-8de8-7d49afc7d145) 保存中英文测试说明并启用现有两组。未新建测试者、未修改 Mac TestFlight 或发布到 App Store。

依赖 REL-01a ce49bc3f，和 REL-01b 共用同一份构建源码。本仓库原创，未移植其他 PR 或 issue。

本次 `xcodebuild archive` 与 `xcodebuild -exportArchive` 均成功。发行签名、描述文件、UIDeviceFamily [2]、dSYM UUID、版本与 0.4.5-3 标记、11 份 LCC 和 `scripts/package-film-data.sh verify` 的 22 份表全部通过。iPad 与 Mac 包使用独立密钥，无散装表、原片或测试插件。原始回执和检查结果位于本地 `local/testflight-045-3/`，归档位于 `.build/testflight-045-3/Photons-Studio-iPad-0.4.5-3.xcarchive`。2026-12-19 美东时间 21 时 02 分上传。App Store Connect 两组的 Builds 页面分别确认 iOS 0.4.5（3）在 Developer Beta（6 人）显示 Testing，在 Private Beta（1 人）显示 Waiting for Review，已勾选通过后自动通知。

送审记录只反映提交时状态，未验证外部审核结果或实际安装。外测保留原 iOS 0.4.4（1）Testing，避免审核期间中断。物理 iPad 上 IQ4 原始 IIQ 的兼容性未验证，模拟器和 Bayer DNG 的结果见 PAD-02。回退 Git 记录不能撤回测试，已占用的构建号不可复用。
