# 飞思 IQ4 macOS 内测

验收样片为 `P0007775.IIQ`（IQ4 150MP）。按依赖顺序独立交付。

| 编号 | 范围 | 依赖 |
| --- | --- | --- |
| IIQ-01 | macOS 辅助进程、打包及 Bayer 格式校验 | 无 |
| IIQ-02 | 图片库直接导入、预览、编辑和导出，切库释放图片转换缓存 | IIQ-01 |
| IIQ-03 | LCC 灰片串行转换、创建配置及释放临时文件 | IIQ-01、IIQ-02 |
| IIQ-QA | 打包及 IQ4 实际入口验收记录 | 前三项 |

## IIQ-01 · 独立 Bayer 转换

`PhotonsCore/IIQBayer.swift` 按扩展名识别 IIQ。随 Mac 包分发的独立 arm64 dnglab 0.8.0 将原件解包为无压缩 16 位单通道 Bayer DNG。转换器校验 IFD0 的 CFA、采样数、位深、压缩方式和 2×2 色阵后才发布文件。失败时释放工作目录。Apple Core Image 继续承担显影。

`Vendor/dnglab`、打包与签名脚本、第三方声明含上游发布包、对应源码和许可证。上游提交为 `ae01bcb2d0f8a74f9dfbb9f7b5c7e315c8e668b7`。未新增 Swift 包依赖。本内测面向 Apple Silicon。

验证：`scripts/bundle-iiq.sh` 通过两个 SHA-256 校验并签名；`swift test -c release --filter IIQBayerTests` 加上样片及打包工具路径，执行 1 项通过。苹果从输出读到 14204 × 10652，空 IIQ 返回错误，未留下部分输出。未验证 Intel、其他后背或 iPad。
