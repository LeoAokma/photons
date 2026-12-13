# Photons Studio 0.4.0（1）TestFlight

起点为 `95e87df5`，包含 [照片拖放与性能审查](drop-performance-20261213.md) 和 [DNG 与 LCC](dng-lcc-20261213.md) 的本地提交。未引入外部代码、PR 或 issue。

|追踪编号|验收|依赖|
|---|---|---|
|TF0401-VERSION|两端版本 0.4.0、构建号 1|上述源码|
|TF0401-LOCAL|编译并打开 Mac 本地版|VERSION|
|TF0401-MAC|签名、核验和上传 Mac 归档|VERSION、LOCAL|
|TF0401-IPAD|签名、核验和上传 iPad 归档|VERSION，上传在 LOCAL 之后|
|TF0401-VERIFY|核对两端服务器状态|MAC、IPAD|

## TF0401-VERSION

Mac 的 `scripts/App-Info.plist` 和 iPad app 的 Debug、Release target 从 0.3.6（3）同步调整到 0.4.0（1）。`plutil -lint` 两个文件均通过，回读确认版本和构建号。`python3 -m unittest discover -s scripts/tests -p 'test_testflight.py'` 10 通过。此项仅更新版本，签名与上传另记。回退源代码不能撤销已交付的 Apple 构建。
