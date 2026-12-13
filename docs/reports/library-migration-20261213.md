# Lightroom 迁移与 Photons 多库合并

起点为 `1311adea`。所有改动都是本地实现。原始 .lrcat、照片和生成的测试库均不进仓库。

|编号|验收|依赖|
|---|---|---|
|LIB-EXPORT|导出不同编辑时保留各份和原片|起点|
|LIB-SHARED|删除副本时保护仍被引用的原片|起点|
|LIB-LR|只读转换 Lightroom 目录|起点|
|LIB-ADJUST|选择是否转换原先调整|LIB-LR|
|LIB-MERGE|库间预检、合并、新建及安全写回|LIB-LR、LIB-ADJUST、LIB-SHARED、LIB-EXPORT|
|LIB-AVAILABLE|保留仍可访问的版本|LIB-MERGE|
|LIB-READ|拒绝损坏的记录|LIB-LR、LIB-MERGE|
|LIB-NEUTRAL|关闭调整后的中性记录去重|LIB-ADJUST、LIB-MERGE|
|LIB-MIGRATE-UI|Mac 迁移菜单、进度与切库|LIB-LR、LIB-MERGE|
|LIB-MERGE-UI|多库选择、预警及写入目标|LIB-MIGRATE-UI|
|LIB-RECONNECT|后台核对恢复访问的原片|LIB-LR|
|LIB-CHECK|样本验收和提交索引|上述各项|

## LIB-EXPORT · 同批导出共享原片的编辑版本时保护原件并分配独立文件名

基于 1311adea，无额外依赖。BatchExport 的覆盖策略原来允许多个任务同时写同一文件。现在保留历史输出的覆盖语义，预留批内源路径，为同批冲突自动分配数字后缀。

本次验证用 `swift test --filter 'ExportNamingTests|BatchExportTests'`，38 项通过，含同一原片四份导出。

仅保障本次批量导出的路径，仍尊重明确选择的跳过策略。未测多个进程同时写入。回退后同名版本可能相互覆盖。

## LIB-SHARED · 删除单个编辑版本时保留其余版本共用的原片

独立于 LIB-EXPORT。原先每个选中的条目都尝试回收原片，现按实际路径核对全库引用，包含未显示的条目。确认窗口与执行共用相同规则，最后一份才回收，回收失败保留对应行。

本次验证用 `swift test --filter 'LibraryRemovalUITests|MissingFilesTests'`，16 项通过，用注入的回收动作验证。

范围是当前库，无法检查另一份独立库是否仍引用同一路径。未操作系统废纸篓。回退会使共享原片重新面临误删除风险。

## LIB-LR · 将关闭的 Lightroom Classic 目录转换为独立 Photons 临时库

基于现有 v10。LightroomMigration 在临时目录中仅读取 .lrcat 主文件的私有副本，拒绝预览、辅助包和可检测到的活跃日志。原片用引用路径和完整 SHA-256，失联条目在原路径恢复后建立真实哈希。保留虚拟副本、星级、旗标、色标、静态相册、关键词、堆叠及当下的调整文本。未改原目录，取消或失败只丢弃新建的临时结果。

本次验证用 `PHOTONS_LR_FIXTURE=… swift test --filter 'LightroomMigrationTests|MissingFilesTests'`，15 项通过。首次实际目录暴露 WAL 无共享内存时只读打开报错，已改为在临时副本上初始化，再用 query_only 约束查询。修正了测试误用只含堆叠封面的投影。重新打开样本转换结果，119 条、0 缺失、0 跳过、19 堆叠共 77 张、1 张有评分、119 条调整文本，完整性及原库 SHA 检查通过。

本步尚无入口。仅支持已验证的 SQLite 表结构和本机绝对路径，可读原片按 Photons 元数据解析。未转移动态智能集合、预览和调整历史。原始调整保存在按资产关联的 lightroom_edits 表。后续 LIB-ADJUST 另加可选的显影转换。回退需同时移除依赖入口。

## LIB-ADJUST · 允许在目录转换时完全跳过 Lightroom 显影参数

依赖 LIB-LR（72f471d4），按后续要求新增开关，默认开启。关闭时 SQL 不联接显影表，也不保存调整文本或添加编辑步骤，保留原片引用、整理信息和虚拟副本。开启时仅读取顶层标量，不执行脚本，按 Photons 范围映射基础明暗、色彩、质感、清晰度、去雾、自定义白平衡、裁切与角度。可在历史中撤回。

本次验证用 `swift test --filter LightroomMigrationTests` 指定真实目录，7 项通过；附加 `PHOTONS_LR_SKIP_EDITS=1` 单跑真实样本 1 项通过。两次都使用全新临时照片库，均导入 119、缺失 0、跳过 0、堆叠 19、评分 1。开启时映射 21 份编辑并保留 119 条参数，关闭时映射及保存均为 0。裁切边界测试首次遇到双精度舍入，改用 1e-10 误差。

渲染引擎不同，颜色和细节不保证逐像素相同。曲线、蒙版、配置文件及 AI 效果不参与显影。回退需同步移除界面开关。

## LIB-MERGE · 在写入前检测照片库冲突并用独立版本保留编辑和历史

依赖 LIB-LR、LIB-ADJUST、LIB-EXPORT 和 LIB-SHARED。LibraryMerge 在私有快照中核对完整内容哈希、当前参数、历史游标与步骤、评级、旗标、色标、拍摄标注及 Lightroom 记录。跨库相同版本按数量去重，保留库内已有副本。不同版本在独立相册可逐个导出，含堆叠内照片。MergeCollections 重映射相册、关键词、预设和导入历史。引用保留路径，托管原片分目录复制并校验。另存通过同目录临时包完成，原地操作先备份数据库，校验目标版本后在一个事务内追加。

本次验证用 `swift test --filter 'LibraryMergeTests|StackModel378Tests|AlbumCRUDTests|IndependentImportTests|FilterDimensionTests'`，51 项通过。输入均为测试生成的临时库，包含三库同源不同编辑、ID 冲突、撤销历史、跨库去重、重开、原片同名、堆叠、关键词与标注、正在使用的目标、过期预检、备份、取消和触发器中断回滚。

历史或原始调整记录不同会保守地留下额外版本。每张照片最多归入一个堆叠，现有堆叠优先。未验证断电或远程盘。回退本提交无法撤销用户已执行的文件操作，原地合并前的数据库保存在目标的 backups 下。

## LIB-AVAILABLE · 合并时保留失联记录之外可读取的原片

依赖 LIB-MERGE。先前首个库若是失联引用，仍会把后续可用原件判为重复。现按书签解析引用根与访问状态，分开保留可用和失联版本。仅可用性差异不报编辑冲突。相同来源根缺少授权时采用可用书签。

本次验证用 `swift test --filter 'LibraryMergeTests|SourceAccessTests'`，9 项通过，含故意移除测试目录引用且另一库有托管原件的用例。

未测外置卷和分发版跨授权迁移。回退后可能遗漏可读版本。

## LIB-READ · 遇到损坏的目录记录时中止转换并清理临时结果

依赖 LIB-LR 和 LIB-MERGE。外库行的必填字段若为空，通过 GRDB 强制下标读取可能直接退出。改用可抛错的 decode，并拒绝循环相册层级。

本次验证用 `PHOTONS_LR_FIXTURE=… swift test --filter 'LightroomMigrationTests|LibraryMergeTests'`，14 项通过。新增空堆叠 ID，验证转换抛错、无残留。独立临时库再次核对 119 张实际样本。

未遍历所有第三方数据库格式或损坏情形。回退会重新引入相应解析风险。

## LIB-NEUTRAL · 只迁移目录时与直接导入的中性原片正确去重

依赖 LIB-ADJUST 和 LIB-MERGE。原生 import 基线游标是 0，转换基线原先用 1 使同一张未编辑的照片出现伪冲突。统一基线，已有实际编辑仍使用步骤 2。

本次验证用 `swift test --filter 'LightroomMigrationTests/testCatalogOnly|LightroomMigrationTests/testAdjustmentToggle|LibraryMergeTests'`，8 项通过。实际用临时 PNG 分别跑 ImportService 和关闭调整的 LightroomMigration，检查重复 1、冲突 0。

只处理未编辑基线。对确实不同的额外历史仍保守保留。回退后中性版本可能重复。

## LIB-MIGRATE-UI · 在文件菜单提供可选显影调整的 Lightroom 迁移流程

依赖 LIB-LR、LIB-ADJUST、LIB-MERGE 及三项校正。AppKit 新增 Lightroom…，默认勾选“包含原先的调整”，说明近似转换范围和预览排除。后台转换与预检提供可取消的进度面板。转换完成才选择合并或新建。合并当前库不再选择文件夹。单独保存可选原目录或新文件夹，自动避免重名，再选择打开或保留当前库。附中英界面。

本次验证用 `PHOTONS_LANGUAGE=zh-Hans swift test --filter 'LibraryTransferUITests|RecentLibraryUITests|ImportUITests'`，29 项通过。首次扩展测试发现改变了原菜单顺序，已改在授权入口下方另组并复测。模拟选择的测试库都在临时目录，验证开关、进度窗口结束、合并刷新、保留、打开、取消、同名保护。

未使用用户当前库。未测分发沙盒和人工选盘，沙盒没有同目录写权限时需要选择该目录授权。回退移除入口和进度组件，同时需回退独立合并入口。

## LIB-MERGE-UI · 在文件菜单提供多库选择、原库写回和另存流程

依赖 LIB-MERGE 与 LIB-MIGRATE-UI。通过 AppKit 原生多选面板收集 Photons 照片库，允许跨文件夹继续添加和移除，按路径区分同名库。默认另存新库，可输入名称或明确选择写回某原库。确认页列出目标、去重、冲突和备份提示，成功后给出冲突相册和备份位置。

本次验证用 `PHOTONS_LANGUAGE=zh-Hans swift test --filter 'LibraryTransferUITests|RecentLibraryUITests|ImportUITests|LibraryMergeTests'`，31 项 UI、6 项合并测试通过。覆盖菜单、同名库各自的精确路径、禁止嵌套另存、预检取消无落盘。

测试使用隔离的新库与程序驱动的选择，没有实际覆盖用户文件。未人工验证跨外置卷多选。回退只移除多库入口，原先已写的库不变。

## LIB-RECONNECT · 在后台核对重新连接的 Lightroom 原片

依赖 LIB-LR。离线或暂未授权的原片重新可读时，原来 UI 线程要读取完整文件。现在打开库、授权和重新扫描时先获取可用性，只在有待恢复文件时后台核对哈希。持有文件权限，写入前核对所属根和相对路径，切库后不会把结果显示到另一库。

本次验证用 `swift test --filter 'LightroomMigrationTests/testRestoringOriginal|LibraryTransferUITests|MissingFilesTests|SourceAccessTests|LibraryRemovalUITests'`，26 项通过。覆盖快速检查不提前认定原件可用，后续完整哈希与重新连接。

未验证实际外置盘重挂和超大规模恢复时间。回退不改变此前已核验的哈希。

## 实际样本与操作边界

- 2026-12-13 验证 `Lr-test-catalog.lrcat`。每次均转换到新建库，真实 Lightroom 目录只读，迁移前后主文件 SHA-256 一致。未将测试数据合并到用户现有库。
- 留存 `local/lib-migration/Lr-test-catalog.photonslibrary`。这是启用“包含原先的调整”生成的独立库，未叠加用于制造冲突的测试编辑。数据库 1,507,328 字节，100 张 3FR、19 张 DNG。119 条路径逐一与 Lightroom 记录核对且全部可读，119 个不同哈希，19 个堆叠包含 77 张，1 张二星，21 个调整步骤。没有复制原片或导入预览。SQLite integrity_check 为 ok，foreign_key_check 无行。主网格按原有规则只显示堆叠封面。
- 隔离测试在另一份临时副本中改动一张堆叠内照片的曝光，再合并到第三个新库。118 个相同版本被跳过，1 张原片有两种编辑，共 120 行。冲突相册能读取两个曝光值。两份临时库在验收后清除。
- 另用合成 PNG 创建相反曝光的两个编辑版本，通过 Mac 冲突提示进入相册，导出使用测试渲染器，覆盖模式下写出两个不同的 JPEG，源 PNG 字节不变。没有针对实际原片开展逐像素对照。
- 开发测试包位于 `local/lib-migration/Photons Studio Migration.app`，使用本地签名和现有开发版本设置。未替换已安装应用或更新此前的 TestFlight 构建。

## 提交索引

|追踪编号|本地提交|用途|
|---|---|---|
|LIB-EXPORT|`cf03fdc6`|同批导出共享原片的编辑版本时保护原件并分配独立文件名|
|LIB-SHARED|`dcb973a9`|删除单个编辑版本时保留其余版本共用的原片|
|LIB-LR|`72f471d4`|将关闭的 Lightroom Classic 目录转换为独立 Photons 临时库|
|LIB-ADJUST|`2d7b4b19`|允许在目录转换时完全跳过 Lightroom 显影参数|
|LIB-MERGE|`41bae8be`|在写入前检测照片库冲突并用独立版本保留编辑和历史|
|LIB-AVAILABLE|`87de28fd`|合并时保留失联记录之外可读取的原片|
|LIB-READ|`8e70172b`|遇到损坏的目录记录时中止转换并清理临时结果|
|LIB-NEUTRAL|`e3b55f77`|只迁移目录时与直接导入的中性原片正确去重|
|LIB-MIGRATE-UI|`31e0c6cf`|在文件菜单提供可选显影调整的 Lightroom 迁移流程|
|LIB-MERGE-UI|`eae749a6`|在文件菜单提供多库选择、原库写回和另存流程|
|LIB-RECONNECT|`37596562`|在后台核对重新连接的 Lightroom 原片|
|LIB-CHECK|`git log -1 --grep='^LIB-CHECK '`|验收测试与本记录|

## LIB-CHECK · 验证真实目录的独立转换、单处冲突与版本导出

依赖 LIB-LR 到 LIB-RECONNECT 的功能及导出、共享原片保护。给样本验收增加可选的新建库输出及隔离合并，拒绝已有路径。另用独立的 PNG 临时库操作冲突提示、相册、批量导出和原件检查。只处理测试用新库，没有读写用户正在使用的 Photons 照片库。

本次验证用 `PHOTONS_LANGUAGE=zh-Hans PHOTONS_LR_FIXTURE=… PHOTONS_LR_KEEP_NEW=… swift test --filter 'LightroomMigrationTests|LibraryMergeTests|LibraryTransferUITests|LibraryRemovalUITests|RecentLibraryUITests|ImportUITests|SourceAccessTests|MissingFilesTests|IndependentImportTests|AlbumCRUDTests|FilterDimensionTests|StackModel378Tests|ExportNamingTests|BatchExportTests'`。UI 38、导出 38、目录 74，合计 150 项通过，0 失败、0 跳过。`swift build -c release` 通过，独立本地应用通过 `codesign --verify --deep --strict`。60 条中英文文案的使用与占位符一致，`git diff --check` 通过。

按用户要求仅用新库测试。两份临时库有一份额外调整，已核对去重、冲突及独立导出路径。未验证 Adobe 渲染一致性、正式沙盒、外置卷或全量测试套件。仅在本机验证，不涉及上传或推送。回退测试及报告不会删除本机测试结果。
