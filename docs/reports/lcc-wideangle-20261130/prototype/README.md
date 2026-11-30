# 单张广角 LCC 的数学原型

这是研究代码。传入的数据为 36 行 × 48 列 × 3 通道、横幅、相机线性 R/G/B 取 log₂ 后的数组。输出的 map 为同尺寸 log₂ 校正增益。robust 使用单一位置，robust_blend 使用固定验证参数混合实测场。若需要白板兼容分支，可直接调用 guarded.automatic(lens, observed, current_position, current_gain, conservative=True)。最后两个位置参数来自实际现版求解器；conservative=False 选用单一数学位置。对 candidate 混合不宜把返回的平均位置当作确认过的拍摄数据写回。

在本仓库根目录执行下面的命令。需要能编译工程的 macOS、本机已安装的三个 CFV 100C 镜头标定，以及 Python 的 NumPy、SciPy。复制到独立临时目录后运行，避免在报告目录留下大文件。

```bash
work="$(mktemp -d)"
cp docs/reports/lcc-wideangle-20261130/prototype/* "$work/"
swift build -c release
bin="$(swift build -c release --show-bin-path)"
for b in "$bin"/*.bundle; do ln -s "$b" "$work/"; done
swiftc -O -I "$bin" "$work/atlas.swift" \
    "$bin/PhotonsPanorama.o" "$bin/PhotonsFileAccess.o" "$bin/PhotonsExtensions.o" \
    "$bin/NonlocalMatchFilter.o" "$bin/PhotonsCore.o" "$bin/PhotonsLocalization.o" \
    "$bin/PhotonsImageCodecs.o" "$bin/PhotonsCatalog.o" "$bin/GRDB.o" \
    -lc++ -lsqlite3 -o "$work/atlas"
"$work/atlas" "$work"
cd "$work"
python3 - <<'PY'
import numpy as np
import bench
import math_methods

image, truth_mm, true_gain, category = bench.example("43xl-2i", "test", 0)
result = math_methods.predict("43xl-2i", image)["robust_blend"]
interior = np.s_[2:-2, 2:-2, 1]
print(category, truth_mm, result["position"])
print("before EV", true_gain[interior].std())
print("after EV", (result["map"] - true_gain)[interior].std())
PY
```

运行 math_methods.py 可按固定的数据划分重新选择验证参数、执行合成盲测。原型对极黑与饱和的屏蔽、完整 RAW 重建、手动对齐及导出均需与产品现有路径集成并验证。
