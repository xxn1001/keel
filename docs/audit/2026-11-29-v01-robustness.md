# v0.1 稳健性审计（2026-11-29）

> 范围：`origin/main` `1b72afd`，以及本分支上的修复。
> 方法：7 个 finder（lens 1-7）并行读代码，按"实际会做什么"提发现；
> 对每条 blocker/major 单独起 skeptic 反驳；未反驳掉的才进入修复。
> 环境：E0 静态检查 + 本机 host 实验 + E2 QEMU KVM smoke；未做真机 E3。

## 1. 总表

| id | lens | severity | where | 一句话 |
|---|---|---|---|---|
| A-01 | 3 | major | `src/installer/main.c` step_discover；`board/common/initrd/lib/discover.sh` | 发现锚点不校验 `--disk`：旁边有 `PARTNAME=system` 的盘时，目标盘会被重新分区后装到错误盘或直接失败 |
| A-02 | 1/2/3/7 | major | `src/lib/keel/fs.c`；`src/installer/main.c` check_disk | 挂载/VG 检查对 `/dev/disk/by-id` 和 btrfs 匿名设备失效；`--disk` 还接受分区设备 |
| A-03 | 2/3 | major | `src/installer/main.c` disk_has_vg/check_disk/step_lvm | 已有 VG 的盘无法 `--force` 重装；清 GPT 后旧 PV 标签仍让 `pvcreate -f` 失败；别的盘的 `system` VG 会让 `vgcreate` 失败 |
| A-04 | 2/6 | blocker | `src/installer/main.c` check_source；`src/lib/keel/fs.c` keel_write_image | 空的/截断的 UKI 或 recovery.erofs 可以通过校验，安装器返回 0，盘起不来 |
| A-05 | 2/4/5 | major | `keel-boot-repair:20`；`keel-boot-ok:40` | repair 在 bless 前改名当前启动的 counted UKI，bless 永远 EBUSY；marker 只记成功，失败槽的 tries 永远降不到 0；多 counted 文件只处理第一个 |
| A-06 | 4/5/6 | major | `board/common/recovery/init:23`；`tools/mkrecovery.sh:95`；`board/common/initrd/init:60` | recovery erofs 没有 `/mnt`，缺 `e2fsck`；`keel.recovery=1` 要等 discovery 成功才生效；recovery mount 没有超时 |
| A-07 | 4/5/6 | major | `board/qemu/x86_64/post-build.sh`；`docs/layout.md` | `/etc/passwd` 的 root home 仍是只读 erofs 上的 `/root`，`/home/root` 建了但没用；`/root` 还会带出构建机的 shell history |
| A-08 | 6 | minor | `tools/mkinitrd.sh`、`mkrecovery.sh`、`build.sh` | `BR2_REPRODUCIBLE=y` 但 post-image 产物逐次不同；`out/.config` 可能沿用旧路径/旧配置 |

## 2. 详情

### A-01 发现锚点不校验目标盘

- lens: 3
- severity: major
- where: `src/installer/main.c:480`（step_discover）；`board/common/initrd/lib/discover.sh:48`；`board/common/recovery/keel-discover`
- claim: 目标盘经 `partx -a` 新建的分区没有 `PARTNAME`；此时旁边任何一块已有 `PARTNAME=system` 的盘（旧 keel 盘、残留半装盘）会被选为锚点。`step_discover` 只检查四个 by-partlabel 链接存在，不检查链接是否属于 `--disk`。
- evidence:
  - `discover.sh` 只在 `_keel_count == 0` 时才走 blkid 锚点回退；另一个盘的 `PARTNAME=system` 会让 count 非零。
  - 合成 sysfs 复现：`vda` 有 `PARTNAME=system/recovery/data/esp`，`vdb` 有四个无 `PARTNAME` 的分区，fake blkid 返回 `vdb*`；`keel_discover` 打印 `disk=vda ...` 并创建 `../../vda*` 链接。
  - skeptic 反驳了"旧 keel 盘会静默装到错误盘"的最初说法：旧盘的 p3 是 VG `system` 的 PV，`pvcreate --force` 只有一层 `-f`，会在 `step_lvm` 拒绝，安装以 4 退出；目标盘已被重新分区，但没有写错盘、也没有返回 0。
  - 残留风险仍然成立：若旁边是"只有 GPT/PARTNAME、还没有 VG"的半装盘，`pvcreate` 会成功，后续 LVM/mkfs/写镜像会落到这块盘；目标盘只剩新 GPT。
- confidence: verified（合成 sysfs）；skeptic verdict: 原 blocker 断言 refuted，收窄后 major 成立。
- 修复: `keel-discover --disk` + `KEEL_EXPECT_DISK` 过滤锚点和 blkid 回退；C 侧再校验 system 链接属于 `ctx->disk`。回归 fixture 覆盖"旧盘有 PARTNAME + 目标盘靠 blkid"。
- commit: `c56d31c`

### A-02 设备别名、btrfs 挂载和分区设备

- lens: 1/2/3/7
- severity: major
- where: `src/lib/keel/fs.c:42`（same_device）、`:66`（keel_path_is_mounted）、`:112`（keel_path_is_partition）；`src/installer/main.c:329`（check_disk）
- claim: 挂载/VG 检查用路径 basename 拼 `/sys/class/block/<name>`；对 `/dev/disk/by-id/...`、`/dev/disk/by-partlabel/...` 这类别名 realpath 失败，函数返回 0（未挂载/不属于该盘）。btrfs 在 mountinfo 里用匿名 `0:<minor>`，按 major:minor 匹配不到。`--disk` 也没有"必须是整盘"的检查，分区设备会被 `wipefs`/`sfdisk` 写入内部。
- evidence:
  - 用实际 `fs.c` 在本机跑：`/dev/nvme0n1 -> mounted=1`，它的 by-id 别名 `-> mounted=0`；挂载在 `/` 的 btrfs 分区 `/dev/nvme0n1p2`（mountinfo `0:36`）`-> mounted=0`；同一分区 `keel_path_is_partition -> 1`，整盘 `-> 0`。
  - `/sys/dev/block/0:36` 不存在，所以按设备号匹配 btrfs 必然失败。
  - skeptic 确认：`wipefs`/`sfdisk` 的 `O_EXCL` 会在已挂载/被 dm 占用的设备上先失败，因此"已挂载"多数是晚失败/误导错误，而不是静默毁数据；但 by-id + **inactive VG 的整盘 PV** 会让 `wipefs` 成功并毁掉旧 PV；分区输入会在 `partx` 报错前先毁掉分区数据。severity 维持 major。
  - L7-01 还指出：磁盘上挂载的 LVM LV 在 sysfs 里是 `dm-N`，不在这块盘的 sysfs 节点下；本次修了 VG/active 检查和 by-id，但 LUKS/MD/dm 这类栈式设备的挂载仍主要靠 `wipefs` 的 `O_EXCL` 兜底。
- confidence: verified（host 实验 + skeptic）。
- 修复: `same_device()` 先 realpath；mountinfo 额外解析 superblock source；新增整盘检查并拒绝分区设备；`check_disk` 在 wipe 前调用。修复后同一组 host 检查全部返回 mounted=1，分区检查正确。
- commit: `c56d31c`

### A-03 已有 VG 的盘无法重装/清理

- lens: 2/3
- severity: major
- where: `src/installer/main.c:165`（disk_has_vg）、`:329`（check_disk）、`:538`（step_lvm）
- claim: `check_disk` 对任何 `vg > 0` 都返回 3，`--force` 只放行分区表。旧 keel 盘上 p3 偏移固定，整盘 `wipefs -a` 不清 p3 内容；`pvcreate --yes --force` 只有一层 `-f`，对仍属于 VG 的 PV 会要求 `-ff`，于是失败。另有一块盘的 inactive VG `system` 会让 `vgcreate system` 在目标盘已分区/已 pvcreate 后失败。
- evidence:
  - `pvs` 读 on-disk metadata，不需要激活；reboot 后旧 VG 仍是 inactive 但可见。
  - inline LVM 2.03.27：`pvcreate -f -y` 对属于 VG 的 PV 拒绝，`-ff` 才覆盖；`vgcreate` 用 `lvmcache_label_scan` 扫所有设备并拒绝重名。
  - 文件布局实验：p3 固定在 sector 4196352，整盘 wipefs + sfdisk 后 p3+512 的旧 PV 标记仍在。
  - F-011 的"LVM 创建失败：清 GPT 重来"在代码里没有对应路径；恢复树也没有 `vgremove`/`pvremove`。
- confidence: verified（LVM source + 文件实验；skeptic confirmed）。
- 修复: `--force` 允许非激活 VG，但用 `lvs lv_active` 拒绝仍激活的 VG；`disk_has_vg` 额外检测别的盘的 `system` VG 并在分区前拒绝；`step_lvm` 在 `pvcreate` 前对 p3 做 `wipefs -a`。F-011 的 `--force`/失败恢复文字同步修正。
- commit: `c56d31c`

### A-04 空/截断载荷被当成成功

- lens: 2/6
- severity: blocker
- where: `src/installer/main.c:256`（check_manifest）、`:300`（check_source）；`src/lib/keel/fs.c:265`（keel_write_image）
- claim: `check_source` 只 `stat` + `S_ISREG`；`step_esp` 只 `access(F_OK)`；`keel_write_image` 接受 0 字节源。0 字节/截断的 `keel-a.efi`/`keel-b.efi` 会被 `cp` 成空文件，`bootctl install` 不检查 `EFI/Linux/*.efi`，`step_finish` 打印 complete，安装器退出 0，ESP 无法启动。0 字节 `recovery.erofs` 也会被写 0 字节并返回成功；`rootfs.erofs` 是例外，`step_etc` 的 mount 会失败。
- evidence:
  - 代码逐行确认；skeptic 对照 systemd v256 bootctl：`verb_install` 只复制 systemd-boot、写 loader.conf/entries.srel/random-seed 和 EFI 变量，不打开 UKI。
  - `tests/installer/test-dry-run.sh` 原来用空文件做 fixture，证明 `check_source` 接受空文件。
  - `manifest.txt` 有 sha256+size，但 installer 没有任何读取者。
  - skeptic 还指出 `keel_write_image` 不比较实际读取字节数与 stat 到的 size：读到一半被截断也会返回 0。
- confidence: verified（code + systemd source；skeptic confirmed blocker）。
- 修复: 校验 erofs magic（offset 1024）和 PE `MZ`；若 source 有 `manifest.txt`，校验四个文件的 size；拒绝空文件；`keel_write_image` 记录实际读取总量并在与 `source_size` 不一致时失败。测试覆盖坏 UKI、manifest size mismatch、空/错误 magic。
- 残留: manifest 的 sha256 仍未校验；同尺寸内容损坏不在本次范围。
- commit: `c56d31c`

### A-05 boot repair 与 bless 抢同一个文件

- lens: 2/4/5
- severity: major
- where: `board/qemu/x86_64/rootfs-overlay/usr/libexec/keel/keel-boot-repair`；`keel-boot-ok`
- claim: repair 在 sysinit、bless 在 multi-user 之后。repair 把当前启动的 counted UKI（如 `keel-a+8-2.efi`）改名为 `keel-a+10.efi`；systemd-bless-boot 读 `LoaderBootCountPath`，仍指向旧名，旧名、`+0-2`、`keel-a.efi` 都不存在，于是 EBUSY。marker 只记录成功、不记录失败，同一槽成功一次后再次晚失败时，repair 每个 boot 都把 tries 重置为 +10，计数永远到不了 0。多 counted 文件时只处理字典序第一个。
- evidence:
  - systemd 256.17 `boot.c` 在启动时把文件 bump 成 `+left-1-done+1` 并写 `LoaderBootCountPath`；`bless-boot.c` 的 `verb_set good` 以该路径为 source1，失败后 source2=`+0-done`，再找不到就 EBUSY。
  - repair 脚本 `for f in ...; do mv "$f" "$target"; exit 0; done`；`keel-boot-ok` 在 bless 失败时仍写 marker。
  - skeptic 用 HEAD 脚本 + sd-boot bump/bless 模型复现：3 次健康 boot 全部 EBUSY；12 次失败 boot 始终停在 +10；去掉 repair 的对照在第 10 次到 +0-10。
  - skeptic 确认多文件/`mv` 失败分支是 latent，单独只算 minor。
- confidence: verified（systemd source + script model；skeptic confirmed major）。
- 修复: repair 读取当前槽（`/proc/cmdline`），当前槽直接交给 bless；只修 marker 记录的另一个槽；成功修复后写 `/var/lib/keel/boot-repaired`，`keel-boot-ok` 成功时删除，避免同一成功记录反复重置；多 counted 文件取 tries-left 最大者，移到 +10 后删除其余；target 已存在时删除 stale counters。
- 残留: `mv` 失败仍以 0 退出（unit 用 `ExecStart=-`，只影响日志）；同槽 target 已存在时的 stale counter 清理不做。
- commit: `d4cd6d3`

### A-06 recovery 路径不可按文档使用

- lens: 4/5/6
- severity: major
- where: `board/common/recovery/init:23`；`tools/mkrecovery.sh:95`；`board/common/initrd/init:60`
- claim: recovery erofs 只读且没有 `/mnt`；`/run`/`/tmp` 是 tmpfs，`/mnt/root`、`/mnt/etc`、`/mnt/var` 无法创建，F-012 的救援命令全部 ENOENT。`mkrecovery` 没有复制 `e2fsck`（BusyBox 的 fsck 不做 ext4 检查），`vgcfgrestore` 只有 `/sbin/lvm vgcfgrestore` 形式。`keel.recovery=1` 在 discovery 之后才检查，系统分区缺失时先掉 initrd shell；recovery mount 没有超时。
- evidence:
  - `dump.erofs --ls --path=/ out/images/recovery.erofs`（修复前）没有 `mnt`；`out/recovery` 也没有。
  - `out/recovery/sbin` 修复前没有 `e2fsck`/`vgcfgrestore`。
  - F-012:67-73 明确写 `/mnt/root`、`/mnt/etc`、`/mnt/var`。
  - `initrd/init` 的 `KEEL_RECOVERY` 检查在 `keel_wait_discover` 之后；HEAD 没有 recovery-only discovery。
  - `keel_rescue` 的 recovery mount 无 `timeout`。
  - skeptic 反驳了几点：`/proc/cmdline` 空文件实际是 `"\n"`，`read` 返回 0，空 cmdline 不是真实故障；`/sbin/lvm vgcfgrestore` 本身可用，独立 symlink 只是文档命令缺失；`recovery.cpio` 是 ramfs，install mode 的 `mkdir` 不是主路径。`/mnt` 和缺 `e2fsck` 仍成立，major 维持。
- confidence: verified（dump.erofs/out/recovery；skeptic confirmed major）。
- 修复: `mkrecovery` 创建 `/mnt`，加入 `e2fsck`/`fsck.ext4`、`vgcfgrestore`/`vgcfgbackup`；recovery init 在 `/mnt` 挂 tmpfs 并预建 root/etc/var/home/data/esp/usb，`read` 容忍无换行，install source 的 `mkdir` 改为 best-effort；initrd 在 discovery 前处理 `keel.recovery=1`，增加 recovery-only discovery 回退和 10 秒 mount 超时。
- 残留: recovery mount 的 10 秒是硬编码，未纳入 `keel.timeout`；`read` 的 `|| true` 只是防御。
- commit: `1020e76`

### A-07 root home 与构建残留

- lens: 4/5/6
- severity: major
- where: `board/qemu/x86_64/post-build.sh:27`；`docs/layout.md:68`
- claim: `/etc/passwd` 的 root home 是 `/root`，而 `/` 是只读 erofs；installer 只创建 `/home/root`，没有改 passwd。root 是 v0.1 唯一登录账号（serial getty，无 sshd），HOME 不可写，`/home/root` 没被使用。`/root/.ash_history` 还会从 `out/target` 带进 rootfs。
- evidence:
  - 修复前 `out/target/etc/passwd` 和 `out/images/rootfs.erofs` 都是 `root:x:0:0:root:/root:/bin/sh`；`/root` 在 erofs 上 0700。
  - `docs/layout.md:68` 要求改成 `/home/root`；installer `main.c:550` 只建目录。
  - rootfs 的 `/root/.ash_history` 66 字节，与 `out/target/root/.ash_history` 相同；`.ssh` 为空，没有 key。
  - skeptic 反驳了 `/boot` 子项：Buildroot systemd 的 makedevs 每次都会创建 `/boot` 0700；`out/target` 缺 `/boot` 是增量树现象，不是镜像缺陷。因此本 PR 删掉了多余的 `/boot` 创建。
- confidence: verified（image/target；skeptic confirmed major for root home，minor for history）。
- 修复: post-build 把 root home 改为 `/home/root`，清空 `/root` 并重建 0700；`usr/etc` 基线随后生成。测试覆盖 passwd、`/root`、machine-id、os-release。
- commit: `0a87383`

### A-08 构建产物不逐字节可复现（minor）

- lens: 6
- severity: minor
- where: `tools/mkinitrd.sh:67`；`tools/mkrecovery.sh:129`；`tools/build.sh:62`
- claim: `mkinitrd`/`mkrecovery` 重建树后 cpio 保留新 mtime；`mkrecovery` 的 `mkfs.erofs` 没有固定 UUID/时间；`build.sh` 只要 `out/.config` 存在就跳过 defconfig。`BR2_REPRODUCIBLE=y` 只覆盖 Buildroot 自己的 fs target，不覆盖 post-image。
- evidence:
  - 连续两次 `tools/mkinitrd.sh`（同一 `out/target`）：`400b4f78...` vs `0f71ff41...`；连续两次 `mkrecovery` 的 recovery.cpio、recovery.erofs 也不同；`mkfs.erofs -T/-U` 后两次一致。
  - `cpio --reproducible` 只归一化 inode/device，不归一化 mtime；需要先 `touch` 整个树。
  - `build.sh` 只检查 `-f out/.config`；不比较 `BR2_EXTERNAL_KEEL_PATH` 或 defconfig mtime。
  - skeptic 反驳了 `.uname` 来自宿主：ukify 262 从 `--linux` bzImage 抓版本；`.uname` 是目标 6.12.117。此项不计入发现。
  - 没有文档承诺逐字节可复现；只有 `BR2_REPRODUCIBLE=y` 和 manifest 的 sha256。skeptic 定级 minor。
- confidence: verified（两次构建哈希；skeptic confirmed core/minor）。
- 修复: cpio 前把所有 mtime touch 到 `SOURCE_DATE_EPOCH`，输入排序，使用 `--reproducible`；`mkfs.erofs` 固定 `-T` 和全零 UUID；`mkuki` 显式传目标 kernel release；`build.sh` 在 `.config` 路径或 defconfig 时间不匹配时重新 defconfig；manifest 加入 `rootfs.cpio` 和 `keel-install`。
- 验证: `tests/tools/test-reproducible.sh` 连续两次构建 initrd/recovery/UKI 全部一致；`tests/tools/test-build.sh` 覆盖 stale config。
- commit: `f955ff1`

## 3. 已排除

- A-01 原 blocker 断言（旧 keel 盘会静默装到错误盘并返回 0）：refuted。旧盘 p3 是 VG 的 PV，`pvcreate -f` 会拒绝，安装返回 4；目标盘被重新分区，但没有写错盘。收窄为 A-01 的 major。
- A-06 空 `/proc/cmdline` 让 PID1 退出：refuted。`/proc/cmdline` 即使没有参数也是 `"\n"`，`read` 返回 0；`read ... || true` 只是防御。
- A-06 `vgcfgrestore` 完全缺失：refuted。`/sbin/lvm vgcfgrestore` 可用；缺的是独立 symlink/文档命令，已补。
- A-07 `/boot` 缺失：refuted。Buildroot systemd 的 makedevs 在每次 rootfs 生成时创建 `/boot` 0700；`out/target` 增量树缺它是正常现象。已删掉多余的创建。
- A-08 `.uname` 来自宿主内核：refuted。ukify 262 从 `--linux` 抓版本；显式 `--uname` 只是去掉 autodetect 依赖。
- `discover.sh` 的 `blkid -c /dev/null` 在 initrd 是死的：不是缺陷。`docs/initrd.md` §3.1 已写明 initrd 只有 BusyBox、只走 PARTNAME；recovery 的 util-linux blkid 才走回退。
- `keel-boot-ok` 先 bless 再写 marker：单独看不能制造错误 ESP 状态；真正的问题是 marker 无失败记录和 repair 抢当前文件，已在 A-05。
- `mkrecovery` 把 `/usr/lib` 做成真目录：库在 `/lib`，`/usr/lib` 只放 systemd-boot；没有二进制靠 `/usr/lib/<name>.so` 找库。
- `collect-deps.py` vs `ldd`/`patchelf`/`objcopy`：`ldd` 会在宿主 loader 上跑交叉二进制；`readelf -d` 是正确工具；闭包对现有 initrd 完整。
- `keel_write_image` vs `dd`：`dd` 不会在写第一字节前做目标尺寸检查，也不能稳定映射失败；AGENTS.md 要求写盘逻辑编译。
- `mkinitrd`/`mkrecovery` 自己拼 cpio vs `gen_init_cpio`：已经在用 `cpio`；`gen_init_cpio` 需要另一份清单，增加第二事实来源。
- `cmdline.sh` 用 `set --`/`case` 解析：没有更简单的标准解析器；现有测试覆盖 glob、重复、范围、未知键。
- `keel-update` 在 recovery 不存在：v0.2 功能；v0.1 的 recovery init 明确报错并掉 shell。
- `_keel_dupe` 在新 key 时返回 1：当前调用点都在 `if`/`while` 条件上下文，`set -e` 不触发；latent nit。
- `L7` 的 `blkid -p` 替代手写 partition-table probe：能用但会改变 superfloppy 等边界结果，收益不足；nit。

## 4. 已修的 minor

| id | severity | 内容 | commit |
|---|---|---|---|
| A-09 | minor | `keel.timeout` 超大值/前导零没有按 [1,600] 收敛 | `e16f824` |
| A-10 | minor | initrd 把 `keel.install.disk/source` 当未知参数警告 | `e16f824` |
| A-11 | minor | `test-timeout.sh` 被宿主无关的 `sleep 30` 干扰 | `cb30843` |
| A-12 | minor | `keel_path_has_partition_table` 把 pread 错误当成"无分区表" | `c56d31c` |
| A-07c | minor | `/root/.ash_history` 进入镜像 | `0a87383` |
| A-06b | minor | recovery 缺独立 `vgcfgrestore` symlink | `1020e76` |

## 5. 本次不修

下面只列没有进入本次修复的 minor/nit。A-09/A-10 是已修的 cmdline 边界，A-11 是已修的测试隔离，A-12 是随 A-02 修的 pread 错误；它们保留编号是为了和 finder 的原始清单一对应。

| id | severity | 内容 | 为什么留着 |
|---|---|---|---|
| A-13 | minor | `pvs`/capture 输出超过 64 KiB 时仍可能截断/超时 | 需要数百个 PV；本次已把 4 KiB 提到 64 KiB |
| A-14 | minor | `keel_mkdir_p` 把"已存在但是普通文件"当成功，后续 mount 报错离原因远 | 只影响异常目录状态；错误仍会失败，不会静默成功 |
| A-15 | minor | `mount` 在 mount(2) 完成后被 timeout 杀死时，`m->active` 仍为 0，cleanup 跳过 | 窗口很窄；留下的是 RAM 环境里的挂载，不丢数据 |
| A-16 | minor | 8 GiB 出头的盘 data 分区可能小于 btrfs 最小值，step_data 才失败 | 边界盘；早期错误信息可再改，但不是正常 32 GiB 目标 |
| A-17 | minor | repair 的 `mv` 失败仍 exit 0，unit 用 `ExecStart=-` | 已记录日志；下次 boot 重试；改成失败会让 sysinit 降级 |
| A-18 | minor | manifest 只校验 size，不校验 sha256 | 需要哈希实现或外部 sha256sum；本次先堵住空/截断 |
| A-19 | minor | `docs/testing.md`/`ci.md` 的 `make bootstrap/defconfig/build` 没有顶层 Makefile | 实际入口是 `tools/build.sh`；文档属 maintainer |
| A-20 | minor | `docs/initrd.md` §7.2 的工具清单比 mkinitrd 实际内容宽 | initrd 不需要 btrfs/mkfs 工具；文档属 maintainer |
| A-21 | minor | `keel.fail` 写 `/run/keel/fail.<step>`，ADR-0015 写 `/run/keel/fail` | 现路径更有诊断价值；ADR 不改，报告记录 |
| A-22 | nit | `test-dry-run.sh` 的"regular-file sector size"重复第一组 | 不改变产品行为 |
| A-23 | nit | `_keel_dupe` 在新 key 时返回 1 | 当前调用点都在条件上下文，`set -e` 不触发 |
| A-24 | nit | `mkinitrd.sh` 不检查 `timeout`/`switch_root` applet 是否存在 | busybox fragment 已固定；构建失败会晚但可见 |
| A-25 | nit | `blkid -p` 可以替代手写 partition-table probe | 会改变 superfloppy 等边界结果，收益不足 |

## 6. 验证

运行过：

```sh
sh tests/initrd/run.sh
sh tests/installer/run.sh
sh tests/boot/run.sh
sh tests/tools/run.sh
sh tools/check-ascii.sh
tools/qemu/run-uki-smoke.sh
```

结果：

- 四组测试全部通过；`test-reproducible` 在修复后连续两次构建 initrd、recovery、UKI 全部一致。
- `tools/qemu/run-uki-smoke.sh`：E2 KVM 通过，串口到达预期的 discovery 超时/掉 shell 路径。
- `board/qemu/x86_64/post-image.sh` 通过；`manifest.txt` 现在列出 9 个产物（含 `rootfs.cpio` 和 `keel-install`）。
- `tools/mkrecovery.sh` 后 `dump.erofs` 能看到 `/mnt`、`e2fsck`、`fsck.ext4`、`vgcfgrestore`、`vgcfgbackup`。
- 对当前 `out/target` 跑 `post-build.sh` 后，root 的 home 为 `/home/root`，`/root` 为空。
- 本机用实际 `fs.c` 验证 by-id/btrfs/分区检查的修复前后行为。

未运行：

- 完整 Buildroot 重新构建（`tools/build.sh`）和完整安装器 QEMU 流程。`rootfs.erofs` 仍是审计前的产物；代码与 `out/target` 已修，镜像需要下一次完整构建生成。
- 真机 E3。

## 7. 修复提交

| 发现 | commit |
|---|---|
| A-01/A-02/A-03/A-04 | `c56d31c` fix(installer): validate target disk and payload |
| A-05 | `d4cd6d3` fix(boot): make counted UKI repair safe |
| A-06 | `1020e76` fix(recovery): make the rescue tree usable |
| A-07/A-07c | `0a87383` fix(build): prepare root home |
| A-08 | `f955ff1` fix(build): make post-image artifacts reproducible |
| A-09/A-10 | `e16f824` fix(initrd): handle cmdline edge cases |
| A-11 | `cb30843` test(installer): ignore pre-existing sleep processes |
| A-12 | `c56d31c` fix(installer): validate target disk and payload |
| 文档 | `0e2ebb1` docs(update): align candidate UKI naming with ADR-0015 |
