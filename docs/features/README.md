# 特征索引

> 状态：living document | 更新：2026-11-30
> 特征表（ID / 状态）的**唯一来源**是 [`../outline.md`](../outline.md) 第 2 节。
> 本文只写准入条件和工作流，不复制表。

## 1. 什么能进 features/

**判据一句话**：这个文件描述的，是 **keel 自己定义的东西**，还是 keel 只是把别人的东西装进来？

只有前者进这里。判据是"我们是否拥有它"——要自己写代码、要定义契约、出错时要自己维护机制。

| 进 features/ | 不进 features/（→ 某个 release 的打包清单） |
|---|---|
| erofs root + A/B | 装 podman |
| `/etc` 独立 LV | 装 zram-generator |
| 更新器、安装器、recovery | 装 openssh |
| 启动失败契约、boot counting | 调 VFIO 的 iommu 参数 |
| 我们自己写的状态/备份工具 | 换一个 data 文件系统 |

分不清的时候问：**换成另一个发行版，用户做的事一模一样吗？** 一样 → 打包项。

之所以要这条判据：`features/` 一旦允许"装个包"进来，它就会变成愿望清单，而不是设计文档。

## 2. 编号

- `F-xxx`，三位数字，**一旦分配，不重排、不复用**。
- 降级或删除的编号**留空**，在下面第 6 节的墓碑表里说明去向。
- 新增从当前最大值 +1 开始（现在是 **F-016**）。
- 编号不连续是**记录**，不是错误：它说明"这里曾经有过一个东西"。

## 3. 状态

`idea` / `proposed` / `accepted` / `design` / `implementing` / `done` /
`deferred` / `rejected` / `demoted`

`demoted` 专指"降级为打包项"——文件会被删除，编号进墓碑表。

## 4. 新增 feature

1. 先在 `outline.md` 的特征表加一行（维护者）。
2. 复制 [`../templates/feature.md`](../templates/feature.md) 到 `F-xxx-name.md`。
3. 填 front matter 和 Why/Scope；状态先 `idea` 或 `accepted`。
4. 如果涉及架构决策，写 `questions/Q-xxxx.md`，不要自己拍板。
5. 设计完成改 `design`；开始写代码改 `implementing`；验收通过改 `done`。

### 4.1 设计与实现分开

- `F-xxx` 只用于**文档索引**；不要写进分支名、commit scope、PR 标题。
- 设计阶段分支用 `docs/design-<slug>`，先合设计 PR。
- 实现阶段分支用 `feat/<slug>`，PR 里写 `Design-PR: #123`。
- 设计 PR 只改 feature/ADR/Q，不写代码；实现 PR 不静默改架构。
- 详细规则见 [`../workflow.md`](../workflow.md)。

## 5. 写作要求

- 开头写 `Context`，假设读者没看过其他文档。
- 写清 **non-goals**；范围膨胀是主要风险。
- 接口必须可观察：命令、unit、文件、cmdline、退出码。
- 失败模式必须写：起不来、挂不上、空间不足、回滚失败。
- 验收标准必须是命令/输出，不是"工作正常"。
- 链接 ADR，不复制决策理由。
- 单文件 < 300 行；超了拆成子 feature 或设计文档。

## 6. 墓碑表

编号作废的记录。回答"F-00x 去哪了"。

| 编号 | 原内容 | 现状 | 验收去哪了 |
|---|---|---|---|
| F-007 | zram swap | 降级为 **v0.3 打包项**：装 `zram-generator` + 配置；尺寸决策仍在 [ADR-0009](../decisions/ADR-0009-zram-sizes.md) | `swapon --show` 有 zram；生成器选型见 [Q-0005](../questions/Q-0005-zram-generator.md) |
| F-008 | podman 用户态 | 降级为 **v0.4 打包项** | `podman run --rm hello-world`；模式见 [Q-0001](../questions/Q-0001-podman-mode.md) |
| F-009 | VFIO 设备直通 | 降级为 **future 配置项**（上游 IOMMU + `vfio-pci`） | 范围与兼容性见 [Q-0007](../questions/Q-0007-vfio-scope.md) |

删除前已确认：这三个文件的独有内容（zram 尺寸、容器模式取舍、VFIO 兼容性风险）
都已在对应的 Q 或 ADR 里有归宿，没有只存在于 feature 文件里的知识。

## 7. 分组

| 组 | Features |
|---|---|
| 基底 | F-001, F-002, F-004, F-015 |
| 启动 | F-005, F-006 |
| 更新 | F-003, F-011 |
| 运维 | F-012, F-013, F-014 |
| 未来 | F-010 |

## 8. 模板

- [`../templates/feature.md`](../templates/feature.md)
- [`../templates/adr.md`](../templates/adr.md)
- [`../templates/question.md`](../templates/question.md)
- [`../templates/verification.md`](../templates/verification.md)
