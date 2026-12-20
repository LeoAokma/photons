# 胶片模拟与错误修复提交索引

PR-06 汇总三个独立的上游草稿和个人仓库的 IQ4 修复，按编号链接到可单独审阅的提交。详细记录包括来源、依赖、修改范围、测试和回退顺序。下列数字来自不同阶段且存在重叠，不应相加。

## 胶片模拟

提交到 [chemharuka/photons#10](https://github.com/chemharuka/photons/pull/10) 的草稿，以 3c5ae665 为起点。[胶片模拟详细记录](https://github.com/LeoAokma/photons/blob/a0cc81015abc980fda29c1155824ab9eef1c8290/docs/reports/film-simulation.md)

12 份胶片色表和 10 份频响数据均通过生成器复核，Metal ABI 29 个结构体通过检查。定向回归 243 项通过，1 项黑电平测试缺样片而跳过。另跑英文面板 4 项通过，英文环境下旧格式测试固定期待中文“档”，1 项失败。生成器需要另备模型，未附原始目录或照片。

| 编号 | 提交 | 行为 |
| --- | --- | --- |
| PR-01a | [8b03355a](https://github.com/LeoAokma/photons/commit/8b03355ace42e94e5d6f47b48bf309d8b78f2cf4) | 为显影和预设增加十二种可选胶片响应 |
| PR-01b | [46437098](https://github.com/LeoAokma/photons/commit/4643709884b21420f838866538b8627bddb402d5) | 按片种和曝光模拟胶片空间频率响应 |
| PR-01c | [44d6ab26](https://github.com/LeoAokma/photons/commit/44d6ab26661ea0a585e8fa7d68b416109d382236) | 让胶片颗粒随片种、曝光和原片坐标变化 |
| PR-01d | [e8b849ce](https://github.com/LeoAokma/photons/commit/e8b849ce74c5ff3ccc64921d26098a5f10df42e4) | 胶片显色后按相反档数补偿线性曝光 |
| PR-01e | [b08f10fe](https://github.com/LeoAokma/photons/commit/b08f10fe5f3bbe32a6868be60fdf473f55e9e953) | 用虚拟画幅和成片尺寸计算空间频率与颗粒 |
| PR-01f | [08294196](https://github.com/LeoAokma/photons/commit/08294196c0b0a96ab90000e01c99157f3bfc132b) | 在 Mac 调整面板加入胶片选择、曝光基准与空间效果开关 |
| PR-01g | [a0cc8101](https://github.com/LeoAokma/photons/commit/a0cc81015abc980fda29c1155824ab9eef1c8290) | 在胶片面板显示画幅菜单和成片长边毫米数 |

## 白平衡预览

提交到 [chemharuka/photons#8](https://github.com/chemharuka/photons/pull/8) 的草稿，以 3c5ae665 为起点。[白平衡预览详细记录](https://github.com/LeoAokma/photons/blob/888907b518407f08d7944ec6f5655b636948ea73/docs/reports/white-balance-resident-preview.md)

修改前复现驻留帧与解码参数不一致。修改后 11 项通过，原有 5 ms 的切换照片计时门槛在基线与修改后均超时。

| 编号 | 提交 | 行为 |
| --- | --- | --- |
| PR-02 | [888907b5](https://github.com/LeoAokma/photons/commit/888907b518407f08d7944ec6f5655b636948ea73) | 在解码设置生效前按已显示帧的参数预览白平衡 |

## 批量导出

提交到 [chemharuka/photons#9](https://github.com/chemharuka/photons/pull/9) 的草稿，以 3c5ae665 为起点。[批量导出详细记录](https://github.com/LeoAokma/photons/blob/ddcc36efa0ef90426cfc980a7c6e31118e58b2d6/docs/reports/batch-export-overwrite.md)

新增两项保护原片和同批重名输出的用例，修改前复现，修改后相关 41 项通过。仅保护当前批次已知的输入和输出。

| 编号 | 提交 | 行为 |
| --- | --- | --- |
| PR-05 | [ddcc36ef](https://github.com/LeoAokma/photons/commit/ddcc36efa0ef90426cfc980a7c6e31118e58b2d6) | 批量覆盖导出时避开同批原片和已分配的文件名 |

## IQ4 竖幅、离线原片与图库升级

个人分支 `codex/iq4-library-preview-fixes` 以 6eb15a07 为起点。[专属修复详细记录](iq4-library-port.md)

仅保留在个人仓库。实拍 IIQ、LCC 及图库测试 13 项通过，五帧横向接片为 20996 × 14239。最终定向回归 142 项通过，包含模拟卷重连后自动补做预览的测试。未在物理硬盘上执行卸载。

| 编号 | 提交 | 行为 |
| --- | --- | --- |
| PR-03a | [7f536236](https://github.com/LeoAokma/photons/commit/7f53623683b89bb2f86404dc8964328a31922d60) | 保留竖幅 IIQ 的显影方向并识别错误的 Bayer 缓存 |
| PR-03b | [fb478fc6](https://github.com/LeoAokma/photons/commit/fb478fc6cfc582d20bbbc8a4614510fd613128a3) | 避免重复旋转已转正的 IIQ 预览并隔离旧缩略图 |
| PR-03c | [3fa861ff](https://github.com/LeoAokma/photons/commit/3fa861ff8c66a09a2cd94851af340038de03908d) | 用 IIQ 有效像素与拍摄方向计算接片尺寸并阻止错误拉伸 |
| PR-04a | [d3224e36](https://github.com/LeoAokma/photons/commit/d3224e365928712b6a3a991bdd908660ec40f6a1) | 按卷识别离线原片并在重连前核验来源 |
| PR-04b | [2edb6bf0](https://github.com/LeoAokma/photons/commit/2edb6bf010ca986249ed1468cbe50f0912ee3277) | 离线时只显示当前照片已有的预览并在重连后重绘 |
| PR-04c | [cc940723](https://github.com/LeoAokma/photons/commit/cc940723a6acf20607f2200dca40553186482729) | 响应 Finder 卸载并在文件夹旁提供单独重连入口 |
| PR-04d | [d81a6201](https://github.com/LeoAokma/photons/commit/d81a62010f4a4fabdf5da354bb59058456568509) | 将文件夹状态改为“已断开”和“disconnected”并适配窄侧栏 |
| PR-04e | [eb9c40c3](https://github.com/LeoAokma/photons/commit/eb9c40c31c2b85e283db3653e2cf99095f799701) | 按应用版本和构建号隔离预览与直方图缓存 |
| PR-04f | [beca7b6d](https://github.com/LeoAokma/photons/commit/beca7b6dc32881fa089305d3d13c32c2bead0b73) | 每个构建首次开库时重建全部浏览预览并在重连后续做 |

## 验证边界

各分支独立测试，未将个人分支合并进上游。缺少完整验证所需的指定实拍样本，没有执行全套 make verify。此次整理保留了已发布的应用和用户照片库。
