# keel2 文档地图

> 状态：living document | 更新：2026-11-30
> 本文是入口；先读这里，再按顺序读。**当前进度不写在这里**，见 [`now.md`](now.md)。

## 0. 文档放哪（先定这一条，再动笔）

写之前先回答"这个东西属于哪一类"，放错地方是偏移的主要来源。

| 你要写的是 | 放到 | 例子 |
|---|---|---|
| 系统**现在**是什么样 | [`design/`](design) | 磁盘布局、initrd 挂载顺序 |
| keel **自己定义**的一个能力 | [`features/F-xxx.md`](features) | erofs root、A/B 更新、安装器 |
| 一个**还没定**的问题 | [`questions/Q-xxxx.md`](questions) | podman 用什么模式 |
| 一个**已经拍板**的决定 | [`decisions/ADR-xxxx.md`](decisions) | 维护工具只放 recovery |
| **某一次发布**的范围、计划、验收 | [`releases/v<X>/`](releases) | v0.1 承诺了什么 |
| **一次运行**的证据 | [`evidence/`](evidence) | V6 端到端验收 |
| **一轮审计**的发现 | [`audit/`](audit) | v0.1 稳健性审计 |
| 从未发布、或被否决的草稿 | [`archive/`](archive) | 早期头脑风暴 |
| 现在在做什么 | [`now.md`](now.md) | 一句话，每个 PR 更新 |

两条判据：

- **"装个包就算"的东西不进 `features/`**，它属于某个 release 的打包清单。
- **发布过的东西进 `releases/`，不进 `archive/`**。archive 只放"从来不是真的"。

## 1. 文档分层

| 文件 | 职责 | 变化频率 |
|---|---|---|
| [`now.md`](now.md) | 当前状态：哪个版本在飞、做到哪、下一步、阻塞 | 每个 PR |
| [`outline.md`](outline.md) | 稳定的产品定义：能力清单、磁盘布局、不做什么 | 低 |
| [`roadmap.md`](roadmap.md) | 版本主题与 gate，指向各 release 页 | 中 |
| [`design/`](design) | 系统**现在**是什么样：layout、initrd | 低 |
| [`decisions/`](decisions) | ADR，编号单调递增，append-only | 只增不改 |
| [`features/`](features) | keel 自己定义的能力，一个一文件 | 中 |
| [`questions/`](questions) | 未定问题：选项、建议、阻塞谁 | 到决定为止 |
| [`releases/`](releases) | 每次发布的范围、计划、验收；**发布后冻结** | 冻结 |
| [`verification.md`](verification.md) | 环境分级、假设台账、证据链接 | 中 |
| [`evidence/`](evidence) | 每次运行的证据，一文件一次，append-only | 只增不改 |
| [`audit/`](audit) | 每轮稳健性审计报告 | 只增不改 |
| [`workflow.md`](workflow.md) | 分支、commit、设计 PR、review、merge、release | 低 |
| [`testing.md`](testing.md) | unit / build / integration 分层、标准、证据 | 中 |
| [`ci.md`](ci.md) | GitHub Actions、无 KVM 阶段、job、缓存、artifact | 中 |
| [`lessons.md`](lessons.md) | 从上一个项目提取的通用坑，不引用旧编号 | 低 |
| [`conventions.md`](conventions.md) | 语言、命名、文档模板 | 低 |
| [`glossary.md`](glossary.md) | 中文术语 ↔ 英文标识符 | 低 |
| [`templates/`](templates) | feature / ADR / question / verification 模板 | 低 |
| [`archive/`](archive) | 从未发布或被否决的草稿；不是当前设计 | 不变 |

## 2. 阅读顺序

### 人

1. `README.md`（仓库根）
2. `now.md` —— 现在到哪了
3. `outline.md` —— 这是什么
4. `roadmap.md` —— 版本打算
5. 当前版本的 `releases/v<X>/design.md`（要动手时必读）
6. `features/README.md`，然后读你关心的 `F-xxx.md`
7. `design/layout.md`、`design/initrd.md`
8. `decisions/README.md`，按需读 ADR
9. `workflow.md`、`testing.md`、`ci.md`
10. `verification.md`
11. `lessons.md`

### Agent

1. 本文件
2. `now.md`
3. `conventions.md`
4. `workflow.md`
5. `testing.md`
6. `ci.md`
7. 当前版本 `releases/v<X>/design.md` 中与你的工作项对应的部分
8. 你负责的那一个 `features/F-xxx.md`
9. 它链接的 ADR
10. `lessons.md` 中"适用于"该 feature 的条目
11. `verification.md` 中该 feature 的验证状态

不要一次加载整个 `decisions/` 或 `lessons/`；按 feature 链接读。

## 3. 状态图例

### Feature

| 状态 | 含义 |
|---|---|
| `idea` | 只是想法，没有范围 |
| `proposed` | 范围草案，尚未 accepted |
| `accepted` | 范围已定，可以设计 |
| `design` | 正在写设计 |
| `implementing` | 正在写代码 |
| `done` | 验收通过 |
| `deferred` | 明确推迟，不是 v1 |
| `rejected` | 不做，保留理由 |
| `demoted` | 降级为某个 release 的打包项，编号作废见墓碑表 |

### ADR

| 状态 | 含义 |
|---|---|
| `accepted` | 已生效 |
| `superseded` | 被新 ADR 取代，正文不再修改 |
| `rejected` | 提案被否决，保留理由 |

### 验证环境

| ID | 含义 |
|---|---|
| `E0` | 只能读文档/静态检查；不能启动内核 |
| `E1` | QEMU TCG（无 KVM），慢，可启动 |
| `E2` | QEMU KVM |
| `E3` | 真机（目标服务器） |

## 4. 写作规则（摘要）

- 文档中文；代码/注释/日志/提交/文件名英文 ASCII。详见 `conventions.md`。
- **一个事实只写在一处**；其他文档链接过去。重复是偏移的唯一来源。
- 描述代码行为的段落，**写出它描述的是哪个文件**；文件一改名，这段话就自动显得可疑。
- ADR 只增不改；新决定写新 ADR。
- 未定问题写进 `questions/`，不要藏在聊天里。
- "已验证"必须带环境 + 命令输出；没有证据就写"未验证"。
- 单文件尽量 < 300 行；按 feature 拆。
- 提交前跑 `tools/check-links.sh` 和 `tools/check-ascii.sh`。

## 5. 当前阶段

见 [`now.md`](now.md)。这一节不再重复状态——重复即偏移。
