# CFV 100C 的七组实测暗角与 Photons Studio 发布记录

| 编号 | 交付 | 依赖 |
| --- | --- | --- |
| LCC-28-01 | 七条暗角曲线、cos⁴ 拟合及 43XL 滤镜比较 | 本地用户标定及既有 LCC 解码、校正引擎 |
| LCC-28-02 | 随 Mac、iPad 内置五份新增标定 | LCC-28-01 确认的输入文件 |
| LCC-28-03 | 将实测像高按技术表换为物方视场半角和像方主光线角 | LCC-28-01 |
| TF-28-MAC | Mac 归档、TestFlight 上传、打开本地成品 | LCC-28-02 |
| TF-28-IPAD | iPad 归档和 TestFlight 上传 | LCC-28-02 |

## LCC-28-01 · 2026-11-28 的测量

共 111 张白板。所有镜头使用 Hasselblad CFV 100C。横向后背 102 张参与比较。43XL + IIIC 的另外 9 张是竖向，保留在软件中。IIIC 和 80N 采自 Alpa 12 Max，其余五组采自 Alpa 12 XY，每组 12 张横向。120AA 的光圈字段为空，其余六组标注 f/11。43XL 两组的 ISO、快门分别为 64、1/6 秒和 100、1/10 秒。此次比较以各组自身光轴附近为基准，不能据此计算滤镜的绝对透光率或总曝光代价。

![七组绿通道暗角曲线及 43XL 同位置比较](lcc-falloff-20261128/falloff.png)

像高 r 是标定移轴零点至采样位置的物理距离。表中是环带中位失光，单位 EV，数值越大，归一到中心亮度需要的增益越大。此表每组用自身覆盖，后面的滤镜表逐点取交集。

| 镜头组合 | 20 mm | 35 mm | 45 mm | 名义 15° | 1–50 mm 名义 cos⁴ RMSE | 自由径向尺度 RMSE |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 43XL + IIIC | 0.30 | 1.65 | 3.12 | 0.08 | 0.470 | 0.361 |
| 43XL + 2i | 0.29 | 1.77 | 3.31 | 0.07 | 1.366 | 1.132 |
| 60XL + 2i | 0.07 | 0.43 | 1.04 | 0.04 | 0.269 | 0.144 |
| 80N | 0.21 | 0.63 | 2.25 | 0.24 | 1.008 | 0.688 |
| APO Sironar Digital 105 | 0.15 | 0.42 | 0.65 | 0.28 | 0.098 | 0.006 |
| 120AA | 0.17 | 0.35 | 0.51 | 0.31 | 0.097 | 0.035 |
| 120N | 0.12 | 0.32 | 0.48 | 0.28 | 0.069 | 0.015 |

### cos⁴ 能解释多大范围

理想模型取 θ = atan(r/f)，相对照度为 cos⁴θ，失光 D = 2 log₂(1 + (r/f)²)。中心归一化后，给整幅照度乘常数的效果会消失。另分别检验三种单参数缩放，分别是自由径向尺度 s 替代 f、给理想 EV 曲线乘 a、将线性光量损失乘 b（I = 1 − b(1 − cos⁴θ)）。每个 1 mm 环带等权，使用 1–50 mm 共 50 个环带。按上表顺序，EV 幅度拟合的 RMSE 为 0.330、1.058、0.152、0.636、0.008、0.037、0.016 EV。线性损失幅度拟合为 0.244、0.472、0.169、0.384、0.013、0.041、0.019 EV。

105 在 1–50 mm 的自由径向尺度为 89.0 mm，120N 为 103.7 mm，可很好近似这两条径向中位曲线。该长度是拟合参数。仅在 1–33 mm 拟合 80N 时，径向尺度为 71.9 mm，RMSE 为 0.004 EV，直接外推至 34–50 mm 则达 1.611 EV。60XL、43XL 的外圈也比内圈拟合预期下降得快。角度变化可以解释部分趋势，但在同一名义 15°，七组失光为 0.04–0.31 EV，名义 cos⁴ 预期约 0.20 EV。两支 120 mm 的内圈差异很小，且 120AA 光圈未知，不能用这对标定单独量化设计差异。

像方主光线角随出瞳位置和镜头设计变化。光圈或镜筒的离轴遮挡、中心滤镜、后背的角度响应及拍摄装置也会改变实际曲线。这些标定测量整套系统，不能分离这些因素各自贡献，黑边也不能通过大增益恢复可靠细节。[Edmund Optics 的相对照度、cos⁴ 与渐晕说明](https://www.edmundoptics.com/knowledge-center/application-notes/imaging/sensor-relative-illumination-roll-off-and-vignetting/)

### 43XL · IIIC 与 2i

**零移轴**单张白板，在 CFV 100C 的四角区域（r ≥ 26 mm）直接相对本帧中心测量，中位失光分别为 **0.481、0.472 EV**。普通单张的角部差异约 0.01 EV。下表将移轴组合的平场合并，两个滤镜逐点对齐，只在共同测得的位置统计，环带宽 1 mm。移轴后，同样像高的测点可以落在传感器的其他位置，因此 27 mm 的整圈不等于零移轴时的四角。

| 像高 | 共同环带覆盖率 | IIIC 失光 | 2i 失光 | IIIC、2i 的亮度恢复倍率 |
| --- | ---: | ---: | ---: | --- |
| 20 mm | 100% | 0.297 EV | 0.289 EV | 1.23×、1.22× |
| 27 mm | 100% | 0.706 EV | 0.900 EV | 1.63×、1.87× |
| 30 mm | 100% | 1.021 EV | 1.305 EV | 2.03×、2.47× |
| 35 mm | 97% | 1.651 EV | 1.771 EV | 3.14×、3.41× |
| 40 mm | 81% | 2.197 EV | 2.170 EV | 4.58×、4.50× |
| 45 mm | 36% | 3.120 EV | 3.601 EV | 8.69×、12.13× |
| 50 mm | 15% | 3.595 EV | 9.387 EV | 12.1×、约 670×（2i 已接近黑边） |

在 45 mm 已拍到的方位，IIIC 的中间 80% 落在 2.63–3.34 EV，2i 为 2.70–4.52 EV。50 mm 的大差距只适用于测到的那部分外圈，深暗区的数值对本底和杂散光敏感。对这两套实拍系统，大移轴时优先 IIIC。零移轴或 40 mm 附近的中位数接近，无法支持所有位置都选同一滤镜。

**软件校正的留出验证。** 从各自配置去掉零移轴白板，以剩余横向照片调用产品的 LCCCorrectionField 预测相应增益，再校正各自留出的白板。只在两套预测都覆盖的 5,330 个同位置采样点上，去掉一个整体曝光常数，测量各点偏离本帧中位亮度的绝对 EV。IIIC 的 P50/P95 从 0.076/0.225 降至 **0.027/0.098 EV**，2i 从 0.074/0.215 降至 **0.041/0.193 EV**。IIIC 在这项验证中更平；两轮拍摄的机身和标定密度不同（36 对 12 张横向），这是各自配置的实际预测效果。独立外圈实拍残差、噪声和绝对色偏仍缺乏对照数据。

### 方法、复现与局限

用 Photons 自身的 codec 校验摘要、SHA-256 和网格，取黑电平校正后的 G1/G2 几何均值。旧版 v1 按产品代码再减 2 DN。保留实际移轴坐标和 CFA 数据，在横向后背共同坐标对 log₂(G) 作双线性插值，采样间隔 0.5 mm，不在测量网格外插值。非正绿色块及受它们影响的插值点不参与取对数。每套以 r < 2 mm 的场中位数为参考。图内带状范围是不同方位的 P10–P90，并非置信区间。

为降低白板亮度或移轴位置带来的整体帧间差，取 r ≤ 42 mm 重叠区中同一像点的 log 亮度差中位数，以最小二乘估计每张一个 EV 常数；同一点按帧取中位数。对照组完全不调帧间常数，43XL 在 45 mm 的原始汇总为 3.23/4.19 EV（IIIC/2i），50 mm 为 3.76/10.30 EV。因 2i 与 60XL 各帧常数跨度分别为 1.32、1.09 EV，边缘的精确数值也受归一化影响。零移轴直接比较及留出验证均使用原始曝光，后者使用软件的实际校正算法。

复现需要 macOS、Swift、NumPy、SciPy 及 Matplotlib。在仓库根目录运行以下命令，将最后的输入目录换为包含七份标定的目录即可。所有导出均写入新的临时目录。图及本节数据由同一次运行生成。只验证绿色亮度与平场空间一致性，未验证实际场景的锐度、色彩与信噪比。

```zsh
swift build -c release
bin=$(swift build -c release --show-bin-path)
work=$(mktemp -d)
study=docs/reports/lcc-falloff-20261128
swiftc -O -I "$bin" "$study/field.swift" "$bin"/{PhotonsPanorama,PhotonsCore,PhotonsExtensions,NonlocalMatchFilter,PhotonsImageCodecs,PhotonsFileAccess,PhotonsLocalization}.o -lc++ -o "$work/field"
"$work/field" "$work" Sources/PhotonsPanorama/Profiles/*.photonslcc
python3 "$study/measure.py" "$work" "$work/falloff.png"
```

## LCC-28-02 · 随应用安装的七份标定

分析提交为 `3d5100dd`。从用户当前的 Photons 配置目录逐字节复制五个新文件到共享 PhotonsPanorama 资源包。Mac 和 iPad 的 LCCProfileStore 按原始 UUID 安装，重复打开不会生成副本。曾被用户编辑的同 ID 文件继续使用用户版本。既有两份 Max 标定沿用原有端位迁移规则。五份 XY 标定保留自己的移轴坐标；120AA 的光圈保持空白。

| 配置 | 本地输入与资源 SHA-256 |
| --- | --- |
| 43XL + IIIC | `e89ce631cc7c3aaaf66e4e395565a5850455a5a735c4bf046d9570214976f214` |
| 43XL + 2i | `508a7db927b11e66ce9ee8a3b918ecd4da77c418aa1dc363427d06ad7f63a1fe` |
| 60XL + 2i | `f17da6bd97b3d8ac3e963b20175b25801fd06cc801af2fa86c951d3377326c71` |
| 80N | `9cf93457c31c5726746170f72eaa76071101cd367a20063df2fff255990d2da4` |
| 105 Sironar | `7acdd58c2df5426c7b4249f3a0a3604f78241c6cc41879b35e81e579e4911325` |
| 120AA | `cc85652f6b9554b5783148c1678d48424103986372865f9ceb299a7954b76b61` |
| 120N | `c60655346a99101e8dc5eada9e81d79406286ea14c768f98a286a725e97413da` |

11 英寸 iPad Pro 模拟器通过 `IPadEngineTests.testBundledProfilesUseMeasuredStopsOnIPad`，在引擎目录中查到原两组和五组新增标定，对应机身、张数及端位来源符合原始文件。

Mac 运行 `PHOTONS_PREVIOUS_LCC_BUNDLE=… swift test -c release --filter LCCProfileTests`，8 项通过，重新生成标定的可选项跳过，0 项失败。覆盖干净目录安装、重复安装保留用户编辑、三个旧样例升级以及损坏文件拒绝。七份输入与共享 Release 资源哈希均一致。回退内置资源会影响后续归档，应用已安装的用户文件保留。

## LCC-28-03 · 用技术表将移轴像高换算为角度

![按视场半角和入射角比较实测照度](lcc-falloff-20261128/falloff-angle.png)

每个格子的像高用 `r = hypot(shiftX + x, shiftY + y)` 计算。x、y 是该格子在后背上的位置。仅看后背中心时，r 才等于移轴距离。左图的无穷远物方视场半角估计为 α = atan(r/f′)，右图的像方主光线角估计为 θ = atan(r/L)，其中 L = s′F′ − s′AP，是从轴上出瞳到无穷远像面的距离。例如 43XL 从零点横移 25 mm，后背中心对应 α ≈ 29.3°、θ ≈ 30.2°。斜向移轴及四角都按各自的 r 换算。图上给的是相对于光轴的半角，左右整个视场的夹角还取决于画幅位置。

| 标定 | 技术表有效焦距 f′ (mm) | 后焦距 s′F′ (mm) | 出瞳位置 s′AP (mm) | L (mm) | 20° 视场半角失光 | 20° 入射角失光 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 43XL + IIIC | 44.6 | 2.3 | −40.6 | 42.9 | 0.178 EV | 0.162 EV |
| 43XL + 2i | 44.6 | 2.3 | −40.6 | 42.9 | 0.168 EV | 0.153 EV |
| 60XL + 2i | 60.0 | 3.5 | −54.2 | 57.7 | 0.094 EV | 0.084 EV |
| 80N | 80.3 | 64.7 | −17.9 | 82.6 | 0.443 EV | 0.468 EV |
| 105 Sironar | 105（标称） | — | — | — | 0.487 EV | — |
| 120AA，按 120 ASPH 对应 | 123.6 | 102.8 | −18.0 | 120.8 | 0.512 EV | 0.494 EV |
| 120N | 124.9 | 104.0 | −18.9 | 122.9 | 0.493 EV | 0.480 EV |

左图与右图都用 0–55° 及同一组实测相对照度；右图只纳入有出瞳参数的配置。实线要求至少半个环带有数据，10% 至 50% 的区间用点线表示。全图用理想 cos⁴ 作基准。在 20° 像方角，理想值为 0.359 EV；60XL + 2i 实测 0.084 EV，80N 为 0.468 EV。换算到像方后仍有明显差异。43XL 在 45 mm 处对应 α ≈ 45.3°、θ ≈ 46.4°，两个滤镜共用同一套镜头角度参数。

参数由所给 `APO-Helvetar 43_5.6.pdf`、`APO-Digitar 80_4.pdf`、`APO-Digitar 120_5.6N.pdf`、`APO-Digitar ASPH 120_5.6.pdf` 第一页光学表逐项读出；同目录的 `APO-Digitar XL 43_5.6.pdf` 交叉核实了 43 mm 的对应关系，`APO-Digitar XL 60_5.6.pdf` 补足 60 mm 参数。120AA 按本次给出的 ASPH 表对应。Rodenstock 105 的产品资料列出标称焦距及法兰焦距，缺少出瞳位置。图中的标称参数仅用于物方换算。[Schneider 技术表符号说明](https://schneiderkreuznach.com/en/industrial-optics/knowledge-hub/read-optical-data-sheet) · [Rodenstock 数码镜头规格](https://www.rodenstock-photo.com/sites/default/files/2020-04/Objektive%20digitale%20Fotografie%20e.pdf)

本图估算无穷远对焦的几何角度，忽略畸变、离轴瞳像差与近摄伸长量；现有 profile 没有实测逐光线角度。图中照度来自 CFV 100C 白板。技术表的照度曲线有各自的光圈、物距和归一化像高，没有混入测量。120AA 的标定光圈仍未知。

运行上节的 `measure.py` 会在原图旁同时生成 `falloff-angle.png`。五组有参数的镜头均核对 L ≈ f′ × 瞳放大率（按表格精度允许 0.2 mm），并验证角度反算回原始像高；原图逐字节复核相同。功能提交 LCC-28-02 是 `14401cd2`。本节可独立回退，不影响软件资源。

## TF-28-MAC · macOS 0.3.5 (12)

从 `ef905ebe`（软件资源 `14401cd2`）运行 Release 构建、`scripts/testflight.py` 的 prepare/package，再运行 `xcodebuild -exportArchive -allowProvisioningUpdates`。使用 Photons Studio 主记录，2026-11-28 14:06:29 纽约时间 Xcode 返回 **Upload succeeded**。Apple 使用 Xcode 接收二进制，Codex 内置浏览器用于 TestFlight 状态与分组。[Apple 上传方式](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)

归档的 arm64 主程序和三个 helper 都与对应 dSYM UUID 匹配，严格签名验证、Mac App Store 描述文件校验及 sandbox/全景 worker 诊断通过。七份标定的 SHA-256 与 LCC-28-02 清单逐项相同，归档不含测试 RAW。另组装同一 Release 二进制的本地版，逐字节验证标定并启动。运行中应用路径为 `local/out/studio-035-12-lens-profiles/Mac/Photons Studio.app`，主程序 UUID 与分发包同为 `E84F4DEE-9CC6-3970-B3AB-0B9565360285`，版本 0.3.5 (12)。该本地版沿用开发应用标识及用户资料目录。归档在 `.build/testflight-035-12/`，签名、哈希和上传日志在 `local/testflight-035-12/`。

新增分发验收项 **TF-28-MAC-BETA**、**TF-28-IPAD-BETA**，分别依赖对应平台上传。用户已指定现有 Developer Beta 与 Private Beta，并授权按需提交外测审核。分组和审核状态另行记录。

## TF-28-IPAD · iPadOS 0.3.5 (12)

Mac 上传及本地启动记录为 `33eb6e1d`。iPad 从该提交归档，功能代码与 Mac 相同；使用 `Photons iPad Preview` scheme、`Apps/iPad/Studio.xcconfig`、Release 与 `PHOTONS_INCLUDE_BOSTON_SAMPLES=NO`。包标识为 `com.leoaokma.photons`，设备族为 iPad，最低 iPadOS 18。归档通过 `codesign --verify --deep --strict`。App Store 描述文件匹配标识且没有调试权限或设备列表；应用及 dSYM UUID 为 `38874D88-0475-3BF4-A311-9A9148085326`，七份标定逐项匹配上述 SHA-256，没有测试原片。此轮在 iPad 模拟器验证过配置，在设备签名归档中验证过资源；尚未在实体 iPad 上安装。

2026-11-28 14:12:09 纽约时间，`xcodebuild -exportArchive -allowProvisioningUpdates` 返回 **Upload succeeded**。iPad 设备归档在 `.build/testflight-035-12/Photons-Studio-iPad-0.3.5-12.xcarchive`，Apple 后台的测试组与外测审核状态由 TF-28-IPAD-BETA 记录。

## TF-28-MAC-BETA · Mac 内外测

依赖 TF-28-MAC `33eb6e1d`。2026-11-28，Codex 内置浏览器在 Apple 完成处理后打开 Mac 0.3.5 (12)，将英中两段 What to Test 保存到该构建可用的 English (U.S.) 字段，核对留存的内容，再选中 Developer Beta 和 Private Beta，执行 **Submit for Review**。沿用页面已勾选的获批自动通知设置。随后在两个组各自的 Builds 清单读取同一个 build 12 的平台与状态，Mac 的 Developer Beta 为 **Testing**，Private Beta 为 **Waiting for Review**。核实时 Private Beta 现有测试者数为 0。本次未添加个人测试者。

[Mac build 12](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/d9d4b7f0-00e7-4fe8-8cad-03cca4215ed7) · [Developer Beta 清单](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/80db453c-65e8-44c3-a63e-7a1e5f461aa9/builds) · [Private Beta 清单](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/f5df1ef4-8e90-459a-9fb3-8b23a2f39624/builds)

## TF-28-IPAD-BETA · iPad 内外测及最终回读

依赖 TF-28-IPAD `bbfccb7f`。2026-11-28，在 iOS 的 build 12 详情保存与 Mac 一致的英中测试说明，选择 Developer Beta 及 Private Beta，核实页面预设的获批自动通知，再执行 **Submit for Review**。组内清单随后显示 iOS 在 Developer Beta 和 Private Beta 均为 **Testing**。最终同时刷新两个组的 Builds 清单，macOS 的内部状态仍为 **Testing**，外部仍为 **Waiting for Review**。未在其他设备安装包。Git 回退不会撤回 Apple 的上传或分组。[iPad build 12](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/ios/f672f514-c510-4b10-9e29-3ea9104c5289)

| 追踪编号 | Git 提交 |
| --- | --- |
| LCC-28-01 · 实测及滤镜比较 | `3d5100dd` |
| LCC-28-02 · 双端安装七份配置 | `14401cd2` |
| LCC-28-03 · 技术表角度曲线 | `ef905ebe` |
| TF-28-MAC · Mac 上传和本地启动 | `33eb6e1d` |
| TF-28-IPAD · iPad 上传 | `bbfccb7f` |
| TF-28-MAC-BETA · Mac 测试组及外审 | `07015840` |
| TF-28-IPAD-BETA · iPad 测试组及外审 | 本节所在提交，`git log -1 --grep='^TF-28-IPAD-BETA'` |
