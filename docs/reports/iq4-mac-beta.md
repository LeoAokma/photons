# 飞思 IQ4 macOS 内测

验收样片为 `P0007775.IIQ`（IQ4 150MP）。按依赖顺序独立交付。

| 编号 | 范围 | 依赖 | 提交 |
| --- | --- | --- | --- |
| IIQ-01 | macOS 辅助进程、打包及 Bayer 格式校验 | 无 | `6817cf28` |
| IIQ-02 | 图片库直接导入、预览、编辑和导出，切库释放图片转换缓存 | IIQ-01 | `7aa51b3c` |
| IIQ-03 | LCC 灰片串行转换、创建配置及释放临时文件 | IIQ-01、IIQ-02 | `b8367ec4` |
| IIQ-04 | 修复系统文件面板只授予单个 IIQ 时的引用导入 | IIQ-02 | `c1a49cc7` |
| IIQ-QA | 打包及 IQ4 实际入口验收记录 | 前四项 | `c05baa00` |
| IIQ-TF27 | macOS 0.3.5（27）分发签名及 Apple 上传回执 | IIQ-QA | `4b2d1785` |
| IIQ-GROUPS | TestFlight 测试说明、DB 与 PB 分配 | IIQ-TF27 | 按标题 `IIQ-GROUPS` 查询 |

## IIQ-01 · 独立 Bayer 转换

`PhotonsCore/IIQBayer.swift` 按扩展名识别 IIQ。随 Mac 包分发的独立 arm64 dnglab 0.8.0 将原件解包为无压缩 16 位单通道 Bayer DNG。转换器校验 IFD0 的 CFA、采样数、位深、压缩方式和 2×2 色阵后才发布文件。失败时释放工作目录。Apple Core Image 继续承担显影。

`Vendor/dnglab`、打包与签名脚本、第三方声明含上游发布包、对应源码和许可证。上游提交为 `ae01bcb2d0f8a74f9dfbb9f7b5c7e315c8e668b7`。未新增 Swift 包依赖。本内测面向 Apple Silicon。

验证：`scripts/bundle-iiq.sh` 通过两个 SHA-256 校验并签名；`swift test -c release --filter IIQBayerTests` 加上样片及打包工具路径，执行 1 项通过。苹果从输出读到 14204 × 10652，空 IIQ 返回错误，未留下部分输出。未验证 Intel、其他后背或 iPad。

## IIQ-02 · 图片库与显影

依赖 IIQ-01（`6817cf28`）。原始文件仍是图录、编辑文档和导出任务的来源。未编辑 IIQ 的网格、胶片带、列表、导入后台预览及浏览直方图共用相机内嵌图。进入显影时先检查 Apple 原生 IIQ 能力，当前系统上走 Bayer 兼容路径。其他格式仍用原来的 URL 建立 Apple RAW 滤镜。文件属性标识转换结果；同一库共用结果，跨库清理仅作用于应用缓存中的 `Photons/IIQ/images-v1`。已开始的渲染持有映射而可继续完成。

涉及 PhotonsCore 的 RAW 滤镜入口、PhotonsCatalog 的源 URL 和 EXIF 尺寸、PhotonsUI 的开库与预览请求。Release 构建通过。样片直接显影到 1/8 时为 1776 × 1332，像素 SHA-256 为 `e2032930e0155222a453a50e1e6e87cd20391c7ad182276e2ac9afeb20c7c852`。`photonsctl library import` 实际引用导入一张，`export batch` 导出全尺寸 JPEG，ImageIO 回读 14204 × 10652（17,735,080 字节）。

`swift test -c release --filter 'IQ4LibraryTests|IIQBayerTests|ImportUITests|ExportDecoderSelectionTests'` 在中文界面、真实 IIQ、Bayer DNG 和打包辅助工具环境下 22 项通过。首轮英文环境有既有中文文案断言失败，补齐测试语言和 RAW 对照后全部通过。GUI 导入协调器及预览生产器确认仅生成内嵌缩略图；+1 EV 改变渲染哈希，GUI 批量导出写出 2048 × 1536 JPEG；重复使用、同库重开、开库失败、成功切库及切库前创建的滤镜继续渲染均通过。

## IIQ-03 · LCC 灰片

依赖 IIQ-01（`6817cf28`）与 IIQ-02（`7aa51b3c`）。配置创建器从 IIQ 原件读取尺寸、拍摄方向、ISO、缩略图和文件名。测量时为每张灰片借用一个进程间互斥的临时位置，同一个 Bayer DNG 同时供四通道测量及 6500 K 线性 RGB 参考测量使用。创建、取消和测量错误均释放临时文件；若进程被强制结束，下次启动或使用该位置时清理。持久配置仅包含原有格式的测量网格和元数据。校正场景可以复用当前图片库的图片转换缓存。传感器按 IQ4 150MP 的 53.4 × 40 mm 处理。[飞思规格](https://www.phaseone.com/wp-content/uploads/2021/12/XF_IQ4_Technical_Specs_Brochure.pdf#page=3)

涉及 PhotonsCore 转换生命周期、Mac 启动清理，以及 PhotonsPanorama 的源元数据、灰片测量、配对和 Bayer 校正入口。样片生成 192 × 144 的 R/G1/B/G2 网格；与 Capture One 导出的全尺寸 DNG 比较，各通道按中心归一化后，各自的绝对相对差 95 分位为 0.18%–0.31%，最大单点差 4.89%。这是同一张灰片的数据比较，镜头和后背的其他组合尚待验证。

验证：`IQ4LCCTests` 两项实测通过。配置保存后仅有一个 639,829 字节的 `.photonslcc`，载入并应用到样片的预览覆盖率为 100%。灰片检查和生成配置未写入图片转换缓存；并发两个请求最多持有一个临时 DNG，取消和正常结束后目录均为空。独立沙盒签名探针使用捆绑工具实际通过图片与灰片转换。用样片副本充当场景做传统一对一 LCC，也成功导出 14204 × 10652、16 位 TIFF 并读回清单。该试验验证文件与计算链路，实际摄影校正效果尚需独立场景样片。

第一组 `swift test -c release --filter 'IQ4LCCTests|LCCProfileTests'` 11 项中 9 项通过，2 项为可选配置重建或旧发布资源对照。第二组覆盖 IQ4 图库与 LCC、相机通道、传感器、普通 DNG 和预览缓存，24 项中 22 项通过；外部 Boston DNG 和拼接样片条件不满足，2 项跳过。

## IIQ-04 · 单文件沙盒授权

在独立沙盒容器用系统文件面板直接选 Documents 中的样片，最初图库没有入库。系统提供了样片书签，创建父目录书签时返回 Cocoa 256。此前的进程内导入测试和库内拷贝都没有这个权限边界。修复涉及 PhotonsCatalog 的来源根、可用性扫描与文件访问寿命，依赖 IIQ-02。只在 macOS 引用导入单个 IIQ 且无法为父目录创建书签时，沿用图库的文件夹组织并保存文件本身的授权。重新打开时按需恢复该文件的访问。

实际冷启动沙盒窗口从系统文件面板选中原始 IIQ，图库出现一行 14204 × 10652。网格下 Bayer 文件数为 0，点击“单张照片”后出现一个 307,909,710 字节的转换文件。独立沙盒进程重开外部引用库，0 个离线根、0 个缺失文件，Apple 解码回读尺寸相同。整个过程只选择了样片本身。

图库回归覆盖 IQ4 GUI 导入、来源根的包含关系和独立导入，6 项通过。沙盒窗口重启同一库后转换文件的 inode、修改时间与字节数均相同；打开第二个库后旧转换数为 0。外部文件书签也通过沙盒灰片测量，得到同样的 192 × 144 网格。

## IIQ-QA · 沙盒内测包与样片验收

对应源码为 `c1a49cc7`。Apple Silicon Release 构建通过。沙盒内测应用与独立工具通过 `codesign --verify --deep --strict`，本地压缩包通过 `unzip -tq`。本地包位于 `local/out/iq4-mac-beta-c1a49cc7/Photons-IQ4-macOS-arm64.zip`，SHA-256 为 `293bc984c4c9a1aff02284192c170eb35e28226082a5b1430d7c154a34412629`。

| 样片入口 | 实测结果 |
| --- | --- |
| 从 macOS 文件面板选择单个 IIQ | 图库识别 14204 × 10652。仅浏览时有内嵌预览，Bayer 缓存为零 |
| 进入单张编辑、调整曝光、导出 | 首次打开产生一个约 294 MiB 的 Bayer 文件。+1 EV 改变像素结果。GUI 导出 2048 × 1536，批量全尺寸导出 14204 × 10652 |
| 重开与切换照片库 | 重开保留同一个文件及修改时间。成功切换到其他库后，原库的转换文件数为零 |
| 用 IIQ 灰片建立及应用 LCC | 保存四通道网格与配置，临时 Bayer 文件数归零。相同灰片副本通过场景校正与全尺寸 16 位 TIFF 导出 |

在原样片旁保留了全尺寸和半尺寸 Bayer DNG、Capture One 导出的全尺寸和半尺寸 16 位 TIFF。TIFF 的文件标签均为 RGB、每像素三个样本。用半尺寸 TIFF 建立灰片配置时，在传感器检查处复现错误：像素缩至 7102 × 5326，按保留的焦平面像素密度推算仅为 26.70 × 20.03 mm。全尺寸 TIFF 通过此检查后，在读取 Bayer 数据时失败。直接选择原始 IIQ 已通过相同入口。光学校正效果仅用这一张灰片对照。

## IIQ-TF27 · TestFlight 归档与上传

IIQ-QA（`c05baa00`）验收的源码 `c1a49cc7` 已按 Apple Silicon macOS Release 分发签名，应用版本为 0.3.5（27），App ID 为 `com.leoaokma.photons`。归档核对通过主应用严格签名、描述文件、主程序和四个辅助程序的 dSYM UUID、沙盒 worker 运行、七份内置 LCC 校验和以及样片排除检查。主程序 UUID 为 `797A7688-E95C-318E-8F99-157BEC659F37`。

`xcodebuild -exportArchive` 使用现有 App Store Connect 分发配置上传。Apple 于纽约时间 2026-12-06 23:36:24 返回 `Upload succeeded`，Xcode 返回 `EXPORT SUCCEEDED`。当前记录覆盖已签名归档及 Apple 接收回执。TestFlight 客户端下载安装未验证。

## IIQ-GROUPS · TestFlight 测试组

Apple 处理完 IIQ-TF27（`4b2d1785`）后，已在内置浏览器为 [macOS 0.3.5（27）](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/macos/25f575e8-7732-4a8f-b7a9-aef7e8c18355) 保存中英双语测试说明，包含单文件导入、编辑、全尺寸导出、灰片 LCC 及切库缓存检查。已关联两个既有测试组，保留自动通知选项并提交外部 Beta App Review。

在两个组的构建列表逐一核对了 macOS、版本 0.3.5（27）与同一构建详情链接。纽约时间 2026-12-06 的状态如下。

| TestFlight 测试组 | Apple 显示的状态 |
| --- | --- |
| [Developer Beta](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/80db453c-65e8-44c3-a63e-7a1e5f461aa9/builds) | Testing |
| [Private Beta](https://appstoreconnect.apple.com/teams/a2137f83-9ab5-439c-b535-cc9bbff7703c/apps/6835570029/testflight/groups/f5df1ef4-8e90-459a-9fb3-8b23a2f39624/builds) | Waiting for Review |

PB 测试者的可用时间由 Apple 审核决定。两组沿用各自的测试者名单。发布记录可用 `git log -1 --grep='^IIQ-GROUPS:'` 定位。
