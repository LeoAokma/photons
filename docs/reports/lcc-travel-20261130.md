# LCC 移轴行程约束与 Boston 0604–0607

| 编号 | 提交 | 可验收行为 | 依赖 |
| --- | --- | --- | --- |
| TRAVEL-01 | `789543a6` | 原片独立 LCC 与移轴接片解算、渲染、预览和导出读数遵守行程 | build 21 |
| TRAVEL-02 | `705bcdf9` | 对已有全景进行独立 LCC 时约束旧清单、手动参考和自动解算 | TRAVEL-01 |
| TRAVEL-03A | `ccd0c061` | 核对同一输入切换机身并补齐 iPad 的自定义机身选择 | TRAVEL-01、02 |
| TRAVEL-03 | 本记录的交付提交，可用 `git log -1 --format=%h --grep="Verify local Studio build 22"` 查询 | 安装本地 Mac 应用、打开原图库并复核标注 | TRAVEL-01、02、03A |

## 旧版实测

Boston 四张 B0000604.3FR 至 B0000607.3FR 都在用户图库中标注为 Alpa 12 Max 和 APO-Digitar 43XL + iiic，测试时均无水平和竖直移轴标注。使用原片、内置 43XL + iiic、0°、无读数辅助和无配对平场，生产解算器重现下排 −19.0625 和 −19.1000 mm。整张画布 21,315 × 16,174 px，镜头标定覆盖率为 98.4161%。现有校准将这套机身的实际下止点估为 −18.35 mm，旧搜索又向外放宽 0.75 mm。水平配准推算出的全跨距比机身标称 36 mm 多约 0.24 mm。

## TRAVEL-01 · 原片和接片的光学校正位置

单张和接片共同求解每张传感器中心允许的光轴区间。所选机身决定上下左右的独立行程，机身旋转会交换轴和方向。相同机身与镜头组合有止点实测时，使用实测和机身标称行程的交集。原有平场标定样本及其光度数据保留。接片配准的相对跨度若仅有小幅超程（两端合计最多 1.5 mm），将共同光轴放在两端误差均衡处，只校正触及边界的帧的光学坐标。明显冲突仍报告机身与接片几何不兼容。

改动包括 PhotonsPanorama 的求解、CFA 和 RGB 增益图、覆盖率、快照和导出清单，以及 Mac/iPad 的位置示意和手动预览。来源为本地实现，依赖先前的机身和镜头数据库。两侧超程的真实样本会在清单中保存可选的逐帧毫米修正，旧清单仍可解码。回退时需先回退依赖此几何规则的后续提交。

| 原片 | 原 X / Y (mm) | 修正 X / Y (mm) |
| --- | --- | --- |
| 0604 | +18.16 / +8.75 | +18.00 / +9.85 |
| 0605 | −18.02 / +8.81 | −18.00 / +9.91 |
| 0606 | −18.08 / −19.06 | −18.00 / −17.96 |
| 0607 | +18.14 / −19.10 | +18.00 / −18.00 |

同一组原片的 LCC 校准覆盖率由 98.4161% 变为 100%，逐帧配准像素原点相同，全幅保持 21,315 × 16,174 px。以上位置为受机身约束的光学估计，实际拍摄未记录逐帧移轴读数。覆盖率按现有校准网格计算。

本次验证：提供 Boston 和 Holyoke 原片目录后执行 `swift test -c release --filter 'LCCTravelTests|LCCCrossBodyTests|PanoramaManualLCCTests|LCCPositionReferenceTests'`，14 项通过。Holyoke 496–501 已同时到达左右与上侧止点，向外拖动后读数回到边界，1024 个缩略图采样零变化；另有可行位置拖动及预览、导出的回归。iPad 模拟器 `IPadEngineTests/testStandaloneLCCReviewsChosenFormatAndAppliesExactManualPreview`、`testLCCCoverageCropUpdatesPreviewExportAndCanBeRemoved` 两项通过。

## TRAVEL-02 · 重新打开已有全景后的独立 LCC

依赖 TRAVEL-01（`789543a6`）。已导出全景的自动搜索、清单中的历史位置、手输参考及单轴读数均使用同一行程限制。重新写入的逐帧位置与实际渲染用的光轴一致。预览使用逐帧的毫米修正、原有混合权重和配准变换。Mac 和 iPad 加载记录中的机身与标注，可使用当前选择重新计算。

没有分帧清单的 1:1 平面接片以传感器像素间距还原尺寸。若合成宽度为 48 mm，原传感器为 36 mm，左右对称行程各 18 mm，则其中心只能左右移动 12 mm，剩余宽度已经占用了行程。该限制能约束画面中心，无法恢复每张原片的实际拍摄位置。对真实缺少镜头标定的小范围区域按采样保留覆盖提示。

本次 macOS Release 验证覆盖 54 个不同测试。主命令为 `swift test -c release --filter 'LCCPostProcessTests|LCCSensorFormatTests|LCCTravelTests|LCCCrossBodyTests|LCCProfileTests|PanoramaManualLCCTests|LCCPositionReferenceTests|testRecordedProfileWaitsForCatalogWithoutOverridingManualChoice'`，32 项通过，3 项需要额外输入。再以 0604 历史 DNG 和提交 `a7af2588^` 中的两份旧标定运行几何及升级用例，2 项通过。最初把 build 21 的全部 7 份标定交给专为早期 f/11 双镜头编写的升级测试时预期不匹配，使用其对应历史输入复核通过。另行执行 `LCCQualityTests|LCCCorrectionTests|CameraBodyProfileTests|PanoramaBodyTests`，20 项通过。唯一未执行的是生成新镜头标定资源的可选任务。iPad 模拟器的独立手动预览、LCC 裁切、物理拖动 3 项通过。

外部数据包括 0604–0607 原片、曾导出的 0604 未校正全景 DNG、0641 与 0644 开头的两张全景 DNG、0659 HDR HEIC 和 Holyoke 原片。旧 0604 DNG 中的 −19.1 mm 参考输入落在 −18.0 mm；自动求解四个位置都在行程内。旧文件画布为 21,316 × 16,174 px，校正前后的画布、帧框和逐像素混合权重一致。全景按已保存的渲染 RGB 分布校正。此项回退依赖 TRAVEL-01 的兼容字段与渲染约束，未移植外部提交。

## TRAVEL-03A · 机身类型和自定义行程

依赖 TRAVEL-01（`789543a6`）和 TRAVEL-02（`705bcdf9`）。内置机身的四个标称行程在各自预设中定义。解算时使用当前选中机身，并将机身方向转换到画面方向。特定机身标定的止点只用于对应组合。自定义机身的四向值从保存的配置中读取。Mac 的设置 → 机身信息可创建和编辑自定义机身。iPad 单张 LCC 和接片菜单共用同一机身目录，并能保留已存任务内的机身定义。

用同一张 0607、同一份 43XL + IIIc、同一个 Y = −23 mm 手动参考，校正和清单读回 Max −18、XY −23、自定义（下行程 11）−11 mm。另以两帧水平相隔 40.5 mm 做自动解算，Max/STC 超程，XY 成功。`swift test -c release --filter 'testSame607ReferenceChangesWithSelectedBody|testLargeCalibrationDoesNotRelaxActiveBodyTravelLimits|testStrictBoundsForRotatedAndFixedAxes'` 三项通过。iPad `testPanoramaPickerSelectsCameraFromCatalog` 以模拟器临时配置运行，在接片菜单看到了 XY 并实际选中自定义机身，随后移除了验证配置。此项验证机身行程，镜头校准的实际覆盖仍取决于镜头所拍的平场。原片无需改动。回退此项只影响 iPad 机身菜单及对应测试。

## TRAVEL-03 · 本地 Mac 交付

从干净的 `ccd0c061` 构建 Release，`swift build -c release` 成功。应用与工作进程完成签名，`codesign --verify --deep --strict` 通过；逐份比对 7 个随包镜头标定及简体中文和英文本地化文件。已安装并打开 `~/Applications/Photons Studio.app` 0.3.5 (22)，应用内记录源码 `ccd0c06`。启动参数为既有的 `local/Panorama-Demo.photonslibrary`。通过辅助功能确认图库网格出现，并用只读数据库连接核对应用切换前后共 277 张有效照片、276 条拍摄标注的所有列和 schema 10 完全一致。

确认旧进程已正常退出、旧产物目录只含 build 21 的软件后，将其移入 `~/.Trash/studio-035-21-lcc-library`，可从废纸篓恢复。当前 `local/out/studio-035-22-lcc-travel/Mac/Photons Studio.app` 指向已安装的 build 22。此交付仅完成本地安装及 iPad 模拟器验证；未向 TestFlight 上传或向 Git 远端推送。
