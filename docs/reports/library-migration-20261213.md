# Lightroom 迁移与 Photons 多库合并

起点为 `1311adea`。所有改动都是本地实现。原始 .lrcat、照片和生成的测试库均不进仓库。

|编号|验收|依赖|
|---|---|---|
|LIB-EXPORT|导出不同编辑时保留各份和原片|起点|
|LIB-SHARED|删除副本时保护仍被引用的原片|起点|
|LIB-LR|只读转换 Lightroom 目录|起点|
|LIB-MERGE|库间预检、合并、新建及安全写回|LIB-LR、LIB-SHARED、LIB-EXPORT|
|LIB-MIGRATE-UI|Mac 迁移菜单、进度与切库|LIB-LR、LIB-MERGE|
|LIB-MERGE-UI|多库选择、预警及写入目标|LIB-MIGRATE-UI|
|LIB-CHECK|样本验收和提交索引|上述各项|

## LIB-EXPORT · 同批导出共享原片的编辑版本时保护原件并分配独立文件名

基于 1311adea，无额外依赖。BatchExport 的覆盖策略原来允许多个任务同时写同一文件。现在保留历史输出的覆盖语义，预留批内源路径，为同批冲突自动分配数字后缀。

本次验证用 `swift test --filter 'ExportNamingTests|BatchExportTests'`，38 项通过，含同一原片四份导出。

仅保障本次批量导出的路径，仍尊重明确选择的跳过策略。未测多个进程同时写入。回退后同名版本可能相互覆盖。

## LIB-SHARED · 删除单个编辑版本时保留其余版本共用的原片

独立于 LIB-EXPORT。原先每个选中的条目都尝试回收原片，现按实际路径核对全库引用，包含未显示的条目。确认窗口与执行共用相同规则，最后一份才回收，回收失败保留对应行。

本次验证用 `swift test --filter 'LibraryRemovalUITests|MissingFilesTests'`，16 项通过，用注入的回收动作验证。

范围是当前库，无法检查另一份独立库是否仍引用同一路径。未操作系统废纸篓。回退会使共享原片重新面临误删除风险。
