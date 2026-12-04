# v0.2 自举

> 状态：draft | 更新：2026-11-30
> 目标一句话：**同一台机器能把自己装起来、再升上去、升坏了退回来。**
> 达到这个之后才安排真机实战。

## 1. 为什么是"自举"而不是"更多功能"

v0.1 证明了"装一次能启动"。但一个不能升级的系统，每次改动都要重装——那不是服务器，
是一次性装置。v0.2 把"更新"这条路径打通，之后的版本才有意义：

- 升级路径不通，任何后续版本都得靠重装验证；
- 回滚路径不通，升级就是单向冒险；
- 这两条都要在真机上跑过，才敢说这系统能托管东西。

## 2. 验收（gate）

全部满足才算 v0.2 完成：

| # | 检查 | 期望 |
|---|---|---|
| 1 | 安装 | 从 `recovery.cpio` 装到空盘，重启到登录（v0.1 已有，回归） |
| 2 | 升级 | A → B，一条命令 + 一次重启，无人干预，到登录 |
| 3 | 回滚 | B 起不来时，计数到 0 自动回 A，不丢 `/etc`、`/var` |
| 4 | 保留配置 | 升级前改过的 `/etc` 文件，升级后仍是改过的内容 |
| 5 | 新默认值 | 升级前没改过的 `/etc` 文件，升级后跟新镜像一致 |
| 6 | 真机 | U 盘装一次 + 升级一次，E3 |

第 4、5 条是同一次升级的两面，必须同时成立——只做 4 等于永不更新默认值，
只做 5 等于覆盖用户配置。

## 3. 范围

纳入：

- 产物布局标准化（M1）
- FHS 调整（M2）
- 声明式尺寸（M3）
- 安装器 `--list` 与手动安装（M4）
- 更新器（M5，拆三个 PR）
- `tools/` 充实（M6）
- 一次审计 + 一次验收（M7）

不做：

- `sshd` / 有线网络配置（F-006 的剩余部分，v0.3）
- 自动下载、定时更新、增量更新
- recovery 自我更新（只能靠 U 盘，见 ADR-0016）
- A/B 之外的任何槽

## 4. 工作项

| # | 内容 | 产出 | 依赖 |
|---|---|---|---|
| M1 | 产物布局标准化 | `out/images` / `out/payload` / `out/releases/<id>`；manifest 加 build-id | — |
| M2 | FHS 调整 | 见 §6；安装器建目标目录 | M1 |
| M3 | 声明式尺寸 | `board/common/install-defaults.mk` + `build.local` 覆盖 + CLI 参数 + 容量校验 | M1 |
| M4 | 手动安装 | `keel-install --list`；文档写"进 recovery shell 怎么判断装哪块盘" | M3 |
| M6 | `tools/` 充实 | `tools/lib/{log,wait,qemu}.sh`、`tools/qemu/{run-qemu.py,mk-esp.sh,mk-payload.sh,mk-disk.sh}` | M1 |
| M5a | 更新器：写非活动 LV | `keel-update write`：校验载荷、写 root LV、写 UKI | M1, M6 |
| M5b | 更新器：切槽与 bless | oneshot 切换、成功判定、失败计数；ESP recovery UKI 入口（[ADR-0016](../../decisions/ADR-0016-maintenance-in-recovery.md) §3.1） | M5a |
| M5c | 更新器：`/etc` 三方合并 | 按 ADR-0017 的规则表；冲突落 `/var/lib/keel/etc-conflicts/` | M5b |
| M7 | 审计 + 验收 | `docs/audit/` + `docs/evidence/` 各一份 | 全部 |

顺序说明：

- **M1 最先**：后面每一个 PR 都要引用产物路径，先定好省得改两遍。
- **M2 在 M5 之前**：`/opt`、`/srv` 从"根上不可写"变成"`/var` 下的可写目录"，
  这会改变 `/var` 的内容；更新器一旦上线，再改这个就要处理"老机器的 `/var`
  没有 `opt` 目录"。先改，后写更新器。
- **M6 与 M2 并行，最迟在 M5a 之前**：更新器每个 PR 的验收都要造盘、起 QEMU、注入坏槽，
  现在只有 v0.1 手搓的 `run-uki-smoke.sh`。先把 `mk-disk.sh` / `mk-payload.sh` /
  `run-qemu.py` 做出来，M5 三个 PR 的验证成本会低一个量级，审计时也才能复现。
- **M5 必须拆三个 PR**：写 LV 和切槽可以一起测；`/etc` 合并是唯一会删用户数据的
  代码路径，单独 review、单独用 fixture 测。

## 5. 产物布局（M1 细节）

现状：`out/images/` 里混着 Buildroot 的产物和 post-image 拼出来的东西。post-image
失败时，半成品和成品看起来一样。按生产者分层：

```text
out/
  images/            Buildroot 原始产物：bzImage、rootfs.erofs、rootfs.cpio
  payload/           我们组装的：initrd.cpio、recovery.erofs、recovery.cpio、
                     keel-a.efi、keel-b.efi、keel-install、manifest.txt
  releases/<id>/     可交付单元：硬链接上面两边 + manifest.txt
```

`<id>` = `<YYYY-MM-DD>-<git 短 sha>`，例 `2026-12-01-18c1cf9`。

规则：

- **`--source` 只指向 `out/releases/<id>/`**。安装器不需要知道产物来自哪一层。
- `releases/<id>/` 内部用**硬链接**，不重复占空间；拷到 U 盘用 `cp -L` 变实文件。
- `manifest.txt` 保持**纯校验格式**（`sha256sum -c` 直接能跑）；元数据另放 `release.txt`：
  `build-id`（manifest 的内容哈希）、`version`、`commit`、`date`。
  **build-id 才是身份**，日期和 sha 只是方便人看。
- 不自动清理旧的 `releases/`；`--keep N` 留到需要时再加。

不做"按日期命名目录"的原因：日期不标识内容（一天两次构建就撞名）、会无界增长、
并且把"当前构建"和"归档"混成一个东西。

## 6. FHS 调整（M2 细节）

`/` 是只读 erofs，所以 `/opt`、`/srv`、`/usr/local` 现在**根本写不进去**。把它们指到
`/var`（data 分区）既是 Fedora 的做法，也是唯一让它们可用的做法。

| 链接 | 目标 | 说明 |
|---|---|---|
| `/srv` | `/var/srv` | 服务数据 |
| `/opt` | `/var/opt` | 第三方软件 |
| `/usr/local` | `/var/usrlocal` | 本地安装 |
| `/media` | `/run/media` | 可移动介质；`/run` 是 tmpfs，重启即清 |

注意 `/usr/local` 的目标是 `/var/usrlocal`，**不是** `/var/usr/local`——多一层目录没有
任何收益，反而多一条"谁创建 `/var/usr`"的规矩。

`/mnt` **保留为普通空目录**：FHS 要求它存在，而且挂载不需要写父目录，只读根上照样
能 `mount /dev/sdb1 /mnt`。

配套：

- 安装器在 var 子卷里创建 `/var/srv`、`/var/opt`、`/var/usrlocal`，否则新装的机器上
  这四个链接全是悬空的；
- `/var` 没挂上时它们会悬空——这是可接受的降级（data 坏了本来就要进 recovery），
  但要在文档里写明，免得被当成 bug 报；
- recovery 分区**不改**，保持原样。

## 7. 风险

| 风险 | 对策 |
|---|---|
| `/etc` 合并删掉用户配置 | 规则表里"拿不准一律保留"；单独 PR；fixture 测试 |
| 老机器 `/var` 缺 `opt`/`srv` 目录 | M2 在 M5 之前；安装器和更新器都幂等建目录 |
| recovery 与 root 版本漂移 | root 记录"最低 recovery 版本"，不满足时 `keel-update` 拒绝并提示插 U 盘 |
| 真机硬件差异一次性爆发 | gate 第 6 条要求 U 盘装一次，不把差异全留到 v0.3 |
| 更新器把"半写"当成功 | 写 LV 后校验镜像 magic；UKI 最后写（ADR-0006 的顺序） |

## 8. 不在本文

- 启动链与 initrd 的行为契约：[`design/initrd.md`](../../design/initrd.md)
- 磁盘布局：[`design/layout.md`](../../design/layout.md)
- 更新/回滚的决策依据：[ADR-0006](../../decisions/ADR-0006-update-rollback.md)、
  [ADR-0015](../../decisions/ADR-0015-boot-failure-contract.md)、
  [ADR-0016](../../decisions/ADR-0016-maintenance-in-recovery.md)、
  [ADR-0017](../../decisions/ADR-0017-etc-baseline.md)
