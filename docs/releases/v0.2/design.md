# v0.2 自举

> 状态：draft | 更新：2026-12-04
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
| 2 | 升级 | A → B：载荷放进 `/var/lib/keel/staging/` + `bootctl set-oneshot keel-update.efi` + 两次重启（进 update 条目、进新槽），recovery 里零交互，到登录 |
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
- 自己实现块设备枚举（`keel-install --list`）：recovery 里用现成的 `lsblk`/`sfdisk`，
  不写第二个 `lsblk`
- recovery 自我更新（只能靠 U 盘，见 ADR-0016）
- A/B 之外的任何槽

## 4. 工作项

| # | 内容 | 产出 | 依赖 |
|---|---|---|---|
| M1 | 产物布局标准化 | `out/images` / `out/payload` / `out/releases/<id>`；manifest 加 build-id | — |
| M2 | FHS 调整 | 见 §6；安装器建目标目录 | M1 |
| M3 | 声明式尺寸 | `board/common/install-defaults.mk` + `build.local` 覆盖 + CLI 参数 + 容量校验 | M1 |
| M4 | 手动安装 | recovery 树补 `lsblk`；文档写"怎么判断装哪块盘"（`lsblk` / `sfdisk -l` / `blkid`，不写枚举代码） | M3 |
| M6 | `tools/` 充实 | `tools/lib/{log,wait,qemu}.sh`、`tools/qemu/{run-qemu.py,mk-esp.sh,mk-payload.sh,mk-disk.sh}` | M1 |
| M5a | 更新器：写非活动 LV | `keel-update stage`：校验载荷、写 root LV、写 UKI；**不含 `set-oneshot`** | M1, M6 |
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
失败时，半成品和成品看起来一样。按**可变性**分三层：

```text
out/
  images/            Buildroot 的车间：bzImage、rootfs.erofs、keel-install、
                     keel-update
  payload/           本轮构建的自包含交付物，12 个文件
  releases/<id>/     payload 的不可变快照（硬链接），带 build-id
```

`<id>` = `<YYYY-MM-DD>-<git 短 sha>`，例 `2026-12-04-886c091`；工作树不干净时加
`-dirty`。日期是**构建日期**：不能用 `SOURCE_DATE_EPOCH`——`BR2_REPRODUCIBLE=y` 时它等于
Buildroot 的 `BR2_VERSION_EPOCH`（当前是 `1792683600`，2026-10-22），所有 release
会撞成同一天。

规则：

- **`images/` 只放 Buildroot 写的东西。** 不再产出 `rootfs.cpio`：没有消费者、
  未压缩、几十 MB，`BR2_TARGET_ROOTFS_CPIO` 关掉。
- **`payload/` 自包含**：`images/` 里要交付的文件**复制**进来，不硬链接。
  Buildroot 的 `install` 与 `ukify` 都可能原地改写目标文件（inode 不变），
  硬链接会让上一次的 `releases/<id>` 一起变。复制约 40 MB，换一条硬规则：
  **写进 `payload/` 的每个文件都是 tmp+rename 出来的新 inode。**
- **`releases/<id>/` 只与 `payload/` 共享 inode**，绝不链到 `images/`。
- **post-image 每次 `make` 都跑**（Buildroot 的 `target-post-image` 是 `.PHONY`，
  是 `world` 的依赖），所以它必须幂等：
  - 先在 `releases/.tmp` 里组装，最后一步改名；失败不留半成品；
  - build-id 变了但 `<id>` 撞名（同一天、同一 commit、树脏过）时，目录名退化为
    `<id>-<build-id>`，旧目录原样保留；
  - 内容相同则重建出等价的目录（硬链接，不复制字节）。
- `payload/` 的 12 个文件：`rootfs.erofs`、`bzImage`、`keel-install`（从 `images/`
  复制），`initrd.cpio`、`recovery.erofs`、`recovery.cpio`、`keel-a.efi`、
  `keel-b.efi`、`keel-recovery.efi`、`keel-update.efi`（本机构建），`manifest.txt`、
  `release.txt`（元数据）。
  两个 recovery UKI 都是 kernel + `recovery.cpio`，cmdline **没有 `root=`**；
  `keel-recovery.efi` 进 rescue shell，`keel-update.efi` 只多一个 `keel.mode=update`，
  由它自动 stage 并重启进新槽。
  `keel-install` 是**复制**，不是移动——移走它会让下一次 `make` 的 post-image 失败。
- `manifest.txt` 保持纯校验格式 `<sha256>  <bytes>  <name>`（`sha256sum -c` 直接能跑，
  安装器也按这个格式解析）；只覆盖 10 个产物，不含 `manifest.txt` 与 `release.txt` 自己
  （否则循环）。
- `release.txt` 一行一个 `key=value`：`build-id=`（`sha256(manifest.txt)` 前 12 位）、
  `version=`（`out/target/usr/lib/os-release` 的 `VERSION`）、`commit=`、`date=`（UTC）。
- `--source` 只指向 `out/releases/<id>/`；安装器代码不改。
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

## 7. 尺寸参数（M3 细节）

现在尺寸是 C 里的字面量：`sfdisk_script` 写死扇区数，`lvcreate -L` 写死 GiB。M3 把它们
变成**一处声明、两级覆盖**：

| 变量 | 默认 | 单位 | 含义 |
|---|---|---|---|
| `KEEL_ESP_MB` | 1024 | MiB | `esp` 分区 |
| `KEEL_RECOVERY_MB` | 1024 | MiB | `recovery` 分区 |
| `KEEL_SYSTEM_MB` | 6144 | MiB | `system` 分区（LVM PV） |
| `KEEL_ROOT_MB` | 2048 | MiB | 每个 root LV，A/B **同尺寸** |
| `KEEL_ETC_MB` | 1024 | MiB | `etc` LV |
| `KEEL_DATA_MIN_MB` | 1024 | MiB | data 的下限；不够就拒绝安装 |

声明在 `board/common/install-defaults.mk`，由 `external.mk` 引入；`keel-install.mk`
把它们变成 `-DKEEL_DEFAULT_<X>_MB` 放进 CFLAGS。C 里只留 `#ifndef` 兜底，这样宿主上
直接 `cc` 编单测不需要这套 make 变量。

覆盖顺序：

1. `install-defaults.mk` 的默认值；
2. `build.local` 里的同名变量，`tools/build.sh` 原样传给 `make`；
3. 运行时的 CLI：`--esp-size`、`--recovery-size`、`--system-size`、`--root-size`、
   `--etc-size`（MiB，正整数）。

**Buildroot 不会因为 CFLAGS 变了就重编**。`tools/build.sh` 把最终值写进
`out/.keel-sizes`，与上次不同就删掉 `out/build/keel-install-*/.stamp_built`，让主
`make` 重编这一个包。没有这一步，改了 `build.local` 会静默用回旧二进制。

校验（全部在写盘之前，失败 exit 2；`--dry-run` 走同一套）：

- 每个值 ≥ 1 MiB 的整数，且 `MB * 2048` 不得溢出——`-D` 传进来一个负数会变成
  `ULLONG_MAX`，必须在这里挡住；
- `2 * KEEL_ROOT_MB + KEEL_ETC_MB <= KEEL_SYSTEM_MB`（A/B 和 etc 要装得进 VG）；
- `2 + ESP + RECOVERY + SYSTEM + DATA_MIN <= 磁盘容量`：那个 `2` 是 **1 MiB 主 GPT +
  1 MiB 备份 GPT**。少了它，`DATA_MIN` 在边界上实际只剩 1023 MiB，`--dry-run` 的表
  也和 `sfdisk` 对不上（实测 64 GiB 盘：表里 data 57342 MiB，`sfdisk` 也是 57342；
  9217 MiB 拒、9218 MiB 过）；
- data 拿剩下的全部空间。原来写死的 8 GiB 下限由这条推导，不再单独存在。

尺寸校验失败一律 exit 2（包括「盘太小」），安装器的完整退出码见
[`features/F-011`](../../features/F-011-installer.md) §4。

`--dry-run` 打印最终布局表：每段的起点与大小、每个 LV 的大小。尺寸只影响安装，
不影响已经装好的机器。

## 8. 风险

| 风险 | 对策 |
|---|---|
| `/etc` 合并删掉用户配置 | 规则表里"拿不准一律保留"；单独 PR；fixture 测试 |
| 老机器 `/var` 缺 `opt`/`srv` 目录 | M2 在 M5 之前；安装器和更新器都幂等建目录 |
| recovery 与 root 版本漂移 | root 记录"最低 recovery 版本"，不满足时 `keel-update` 拒绝并提示插 U 盘 |
| 真机硬件差异一次性爆发 | gate 第 6 条要求 U 盘装一次，不把差异全留到 v0.3 |
| 更新器把"半写"当成功 | 写 LV 后校验镜像 magic；UKI 最后写（ADR-0006 的顺序） |

## 9. 不在本文

- 启动链与 initrd 的行为契约：[`design/initrd.md`](../../design/initrd.md)
- 磁盘布局：[`design/layout.md`](../../design/layout.md)
- 更新/回滚的决策依据：[ADR-0006](../../decisions/ADR-0006-update-rollback.md)、
  [ADR-0015](../../decisions/ADR-0015-boot-failure-contract.md)、
  [ADR-0016](../../decisions/ADR-0016-maintenance-in-recovery.md)、
  [ADR-0017](../../decisions/ADR-0017-etc-baseline.md)
