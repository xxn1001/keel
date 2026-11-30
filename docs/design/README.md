# 设计文档

这里描述**系统现在是什么样**。描述"某一版打算做成什么样"的属于
[`releases/`](../releases)。已发布的 release 冻结为历史；未发布的 release 是计划，
不是现状。现状与已发布记录冲突时，以这里为准。

| 文件 | 内容 |
|---|---|
| [`layout.md`](layout.md) | GPT / LVM / 文件系统 / 挂载的精确表 |
| [`initrd.md`](initrd.md) | 启动阶段、P0 脚本、cmdline 校验、超时、失败处理、recovery |

规矩：

- 只写**现在成立**的东西。还没做的写 [`features/`](../features) 或
  [`questions/`](../questions)，别写在这里冒充现状。
- 描述某种行为的段落，写明它描述的是哪个文件（`board/common/initrd/init` 之类）。
  文件一改名，这段话就自动显得可疑——这是最便宜的防腐手段。
- 尺寸、工具清单这类会被别处引用的数据，只在这里写一次，其他地方链接过来。
