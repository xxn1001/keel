# V6 / 2026-11-29 / E2 (QEMU KVM x86_64)

branch: test/v01-acceptance @ c98110a
build: buildroot 2025.02.19, defconfig keel_qemu_x86_64_defconfig
result: PASS

环境：CachyOS x86_64，QEMU 11.1.3，`/dev/kvm`，OVMF 4 MiB。
目标盘 64 GiB raw，安装载荷盘 2 GiB vfat，label `KEELPAYLOAD`。
串口日志在 `out/qemu-v6/*.log`，本文件只摘关键窗口。

## A. 干净重建

做了什么：把旧 `out/` 移到仓库外的 `../keel-out-old-<ts>`（`/tmp` 只有 7.4 GiB，
放不下 13 GiB），从空目录执行 `tools/build.sh`。期望一次构建成功；实际 exit 0，
耗时 1051 s。

```text
build exit=0 elapsed=1051s
keel: build done, jobs=12, images in out/images/
```

九个必需产物：

```text
-rw-r--r-- 7.2M bzImage
-rw-r--r-- 8.2M initrd.cpio
-rw-r--r-- 33M  rootfs.erofs
-rw-r--r-- 21M  recovery.erofs
-rw-r--r-- 21M  recovery.cpio
-rwxr-xr-x 16M  keel-a.efi
-rwxr-xr-x 16M  keel-b.efi
-rwxr-xr-x 49K  keel-install
-rw-r--r-- 788  manifest.txt
```

`manifest.txt` 的 9 个条目全部通过：

```text
$ (cd out/images && sha256sum -c <(awk '{print $1"  "$3}' manifest.txt))
bzImage: OK
initrd.cpio: OK
rootfs.erofs: OK
rootfs.cpio: OK
recovery.erofs: OK
recovery.cpio: OK
keel-a.efi: OK
keel-b.efi: OK
keel-install: OK
```

root home 与 installer 隔离：

```text
$ grep '^root:' out/target/etc/passwd
root:x:0:0:root:/home/root:/bin/sh

$ dump.erofs out/images/rootfs.erofs | grep -c keel-install
0
```

initrd 可复现：连续两次 `tools/mkinitrd.sh` 一致（未设置 `SOURCE_DATE_EPOCH`
时两次都是 `f9d615ad...`）。构建时 post-image 继承 Buildroot 的版本 epoch
`1792683600`；用同一 epoch 重跑得到构建产物 `14b6ba11...`，manifest 仍全 OK。

```text
run1=f9d615ad1cd42136204f680cbb8c5cf136f3c9837155a155836cb8bc2ebfc0b5
run2=f9d615ad1cd42136204f680cbb8c5cf136f3c9837155a155836cb8bc2ebfc0b5
match=yes
restored=14b6ba11e01c97d7da4ae5712a5238d0d047d2116e528d400e7870042cb35617
```

构建日志里唯一的 `error:` 行是 host-gcc-initial 的配置探测
（`cc1: error: no include path in which to search for stdc-predef.h`），
构建继续并 exit 0；`keel-install` 自己的
`gcc ... -std=c99 -Wall -Wextra -Werror -o keel-install ...` 编译行成功。

## B. 安装

做了什么：`recovery.cpio` + `bzImage` 经 OVMF 启动，cmdline
`keel.mode=install keel.install.disk=/dev/vda keel.install.source=/mnt/usb`；
目标 `/dev/vda` 是 64 GiB 空盘，`/dev/vdb` 是 `KEELPAYLOAD` vfat。
期望安装器 exit 0 并出现 `keel: install finished`；实际一致。

```text
keel-install: disk=/dev/vda source=/mnt/usb size=68719476736 force=0 timeout=60
...
keel-install: complete disk=/dev/vda partitions=esp,recovery,system,data \
  lvs=root_a,root_b,etc bytes=88453120
keel: install finished, reboot to continue
```

`--dry-run` 与真实执行的九个步骤顺序一致（真实运行不打印 mount，因此比步骤和
命令集合，不比逐行文本）：

| step | dry-run | real |
|---|---|---|
| validate | `disk=/dev/vda ... size=68719476736` | 同左 |
| partition | `plan: wipefs/sfdisk/partx` | `exec: wipefs/sfdisk/partx` |
| discover | `plan: /sbin/keel-discover --disk /dev/vda` | `discover: waiting...` + `keel: discover: disk=vda ...` |
| lvm | `plan: pvcreate/vgcreate/lvcreate x3/vgmknodes` | `exec:` 同序 |
| write | `plan: write rootfs.erofs -> root_a/root_b`、`recovery.erofs -> recovery` | `write:` 同序 |
| etc | `plan: mkfs.ext4/mount/cp/umount` | `exec: mkfs.ext4`、`exec: cp` |
| data | `plan: mkfs.btrfs/btrfs subvolume x2/...` | `exec:` 同序 |
| esp | `plan: mkfs.vfat/cp x2/bootctl/umount` | `exec:` 同序 |
| finish | `plan: complete ... bytes=88453120` | `complete ... bytes=88453120` |

安装后同一 recovery shell：

```text
$ sfdisk -d /dev/vda
start=2048, size=2097152, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="esp"
start=2099200, size=2097152, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="recovery"
start=4196352, size=12582912, type=E6D6D379-F507-44C2-A23C-238F2A3DF928, name="system"
start=16779264, size=117436416, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="data"

$ lvs -a -o +devices
  etc    system -wi-a----- 1.00g /dev/vda3(1024)
  root_a system -wi-a----- 2.00g /dev/vda3(0)
  root_b system -wi-a----- 2.00g /dev/vda3(512)

$ blkid /dev/vda1 /dev/vda2 /dev/vda4 /dev/system/root_a /dev/system/root_b /dev/system/etc
/dev/vda1: LABEL="KEELESP" TYPE="vfat" PARTLABEL="esp"
/dev/vda2: TYPE="erofs" PARTLABEL="recovery"
/dev/vda4: LABEL="data" TYPE="btrfs" PARTLABEL="data"
/dev/system/root_a: TYPE="erofs"
/dev/system/root_b: TYPE="erofs"
/dev/system/etc: LABEL="etc" TYPE="ext4"

$ dump.erofs /dev/system/root_a | head -4
Filesystem magic number: 0xE0F5E1E2
Filesystem blocksize: 4096
Filesystem blocks: 8200
```

ESP：`loader.conf` 为 `default keel-a*` / `timeout 3`；
`EFI/Linux/keel-a+10.efi`、`keel-b+10.efi` 都在。
`partx -d` 打印 `specified range <1:0> does not make sense`，是 best-effort
清理旧映射的无害输出，安装继续。recovery 树没有 `efibootmgr`，F-011 的
`efibootmgr -v` 项本次未跑；C1 的 OVMF 输出显示 `Boot0002 "Linux Boot Manager"`。

## C. 从磁盘启动

做了什么：关掉安装 QEMU，用同一 OVMF vars 从 `/dev/vda` 启动；默认 A，
systemd-boot 3 秒超时。期望 OVMF → systemd-boot → UKI A → 内核 → initrd →
`switch_root` → 登录提示；实际一致。

```text
BdsDxe: loading Boot0002 "Linux Boot Manager" from .../\EFI\systemd\systemd-bootx64.efi
keel2 v0.1 (0.1) (keel-b+10.efi)
keel2 v0.1 (0.1) (keel-a+10.efi)
Boot in 3 s.
EFI stub: Loaded initrd from LINUX_EFI_INITRD_MEDIA_GUID device path
Linux version 6.12.117 ... #1 SMP PREEMPT_DYNAMIC ...
systemd[1]: systemd 256.17 running in system mode ...
keel login:
```

`findmnt -R /` 关键行：

```text
/      /dev/system/root_a           erofs ro
/etc   /dev/system/etc              ext4  rw
/boot  /dev/disk/by-partlabel/esp   vfat  rw
/var   /dev/disk/by-partlabel/data[/var]  btrfs rw,compress=zstd:3
/home  /dev/disk/by-partlabel/data[/home] btrfs rw,compress=zstd:3
```

```text
$ lvs -a -o +devices
  etc    system -wi-ao---- 1.00g
  root_a system -wi-ao---- 2.00g
  root_b system -wi-a----- 2.00g

$ systemctl --failed --no-pager
0 loaded units listed.
$ systemctl is-system-running
running
```

`bootctl list`：B 是 `keel-b+10.efi`，`tries: 10 left`；A 已被 bless 成
`keel-a.efi`，无计数，`(default) (selected)`。

```text
$ cat /var/lib/keel/boot-ok
2026-11-29T13:03:42Z slot=a boot_id=94aca45c-8e12-4930-a625-c5012b0638e9
```

持久化：

```text
HOME=/home/root
-rw-r--r-- 1 root root 0 /home/root/probe        # C3 创建 + sync，C4 仍在
$ cat /etc/machine-id
eff651ddfa134e5f90469d31879f876b                  # C1/C3/C4/C5/C6 一致
$ cat /etc/hostname; hostname
keel-v6                                           # C2 改写，C3 起持续
```

连续 5 次重启（C2-C6）每次都到登录提示（C2 是 `keel login:`，C3-C6 是
`keel-v6 login:`），`systemctl --failed` 为空，`boot-ok` 每次都写入新的
boot id。C1 首次 `df /` 显示 32.0M/100%，是 erofs 镜像本身的大小，不代表
2 GiB LV 的余量；A-010 因此仍不判 pass。

## D. 故障路径与回退

D.1 四个关键挂载注入，均进 recovery shell（`~ #`）：

| 注入 | 串口关键行 |
|---|---|
| `keel.fail=vglv` | `keel: injecting failure at vglv` / `keel: rescue: vgchange failed or timed out` / `switching to recovery` |
| `keel.fail=root` | `injecting failure at root` / `rescue: root mount failed` / `switching` |
| `keel.fail=etc` | `injecting failure at etc` / `rescue: etc mount failed` / `switching` |
| `keel.fail=data` | `injecting failure at data` / `rescue: var mount failed` / `switching` |

D.2 `keel.fail=esp`：仍到 multi-user，`/boot` 未挂，`boot-ok` 写入。

```text
keel: injecting failure at esp
keel: warn: esp mount failed; continuing without ESP
keel-boot-ok: recorded slot=a boot_id=532d5df7-0472-437d-9c62-37f08ddaab40
$ findmnt /boot; echo $?
1
$ systemctl --failed --no-pager
0 loaded units listed.
```

D.3 `keel.recovery=1` + 坏 system LV：先把 `/dev/system/root_a` 前 2 MiB 写零，
再用 `root=/dev/system/root_a ... keel.recovery=1` 启动。initrd 在 discovery
之前处理 `keel.recovery=1`，仍进 recovery。

```text
keel: rescue: keel.recovery=1
erofs: (device vda2): mounted with root inode @ nid 36.
keel: rescue: switching to recovery
$ vgchange -ay system; dump.erofs /dev/system/root_a; echo dump-rc=$?
erofs: cannot find valid erofs superblock
dump-rc=234
$ mount /dev/system/root_a /mnt/root; echo mount-rc=$?
erofs: ... cannot find valid erofs superblock
mount-rc=255
```

D.4 坏 B 槽：写坏 `root_b`，`bootctl set-oneshot 'keel-b*'` 强制 B 三次，
default 保持安装器的 `keel-a*`。

```text
attempt 1: menu keel-b+3.efi    -> recovery ls: keel-b+2-1.efi
attempt 2: menu keel-b+2-1.efi  -> recovery ls: keel-b+1-2.efi
attempt 3: menu keel-b+1-2.efi  -> recovery ls: keel-b+0-3.efi
final (no oneshot): root=/dev/system/root_a; login ok
bootctl list: keel-a.efi (default) (selected); keel-b+0-3.efi tries: 0 left; 3 done
```

每次 B 尝试的串口都有 `root=/dev/system/root_b`、
`erofs_read_superblock: cannot find valid erofs superblock`、
`keel: rescue: root mount failed`、`switching to recovery`。
补充观察：如果持久 `default keel-b*`（或残留 `LoaderEntryDefault` EFI 变量），
systemd-boot 仍会选 B 到 `+0-4`；安装器默认是 `keel-a*`，实际回退路径应使用
oneshot，不能把 B 设成持久 default。此项记入 notes。

D.5 ESP 故障自愈（干净重跑）：D.3 之后从载荷盘把 `root_a`/`root_b` 恢复成
`rootfs.erofs`（D.3 的破坏证据保留在上一小节），再让 B 成功启动记录 `slot=b`；
把 B 改成 `+2` 并 `umount /boot`；用 `keel.fail=esp` 启动 B，`/boot` 仍不挂但
`boot-ok` 记录 `slot=b`；恢复 ESP 后从 A 启动，repair 还原计数。

```text
B success: 2026-11-29T13:57:01Z slot=b boot_id=ff4ee4ae-...
B+2, umount /boot: findmnt-rc=1
B with keel.fail=esp:
  keel: injecting failure at esp
  keel: warn: esp mount failed; continuing without ESP
  2026-11-29T13:57:06Z slot=b boot_id=4c7d21cb-...
  findmnt /boot -> rc=1
  /boot/EFI/Linux/keel-b+2.efi 仍在
A boot:
  keel-boot-repair: restored keel-b+2.efi -> keel-b+10.efi
  bootctl list: source /boot/EFI/Linux/keel-b+10.efi; tries: 10 left
```

## E. recovery 可用性

在 recovery shell（`~ #`，PID 1 是 `sh`）里：

```text
$ ls -ld /mnt /mnt/root /mnt/etc /mnt/var
drwxr-xr-x /mnt
drwxr-xr-x /mnt/root
drwxr-xr-x /mnt/etc
drwxr-xr-x /mnt/var

$ vgchange -ay system
$ mount /dev/system/root_a /mnt/root
$ mount /dev/system/etc /mnt/etc
$ mount -t btrfs -o subvol=var /dev/disk/by-partlabel/data /mnt/var
$ mount | grep '/mnt/'
/dev/system/root_a on /mnt/root type erofs (ro,...)
/dev/system/etc on /mnt/etc type ext4 (rw,...)
/dev/disk/by-partlabel/data on /mnt/var type btrfs (rw,...,subvol=/var)

$ e2fsck -V | head -1
e2fsck 1.47.2 (1-Jan-2025)
$ vgcfgrestore --help | head -2
  vgcfgrestore - Restore volume group configuration
$ dump.erofs -V
dump.erofs (erofs-utils) 1.8.5
$ sgdisk --version
GPT fdisk (sgdisk) version 1.0.10

$ ls -l /dev/disk/by-partlabel/
data -> ../../vda4
esp -> ../../vda1
recovery -> ../../vda2
system -> ../../vda3
```

recovery 树没有 `findmnt`，所以 E.2 用 `mount` 输出确认；F-012 §5.1 的三行
命令本身全部成功。`vgcfgrestore --help` 只证明工具存在，没有做真实元数据恢复，
A-005 仍不判定。

## 判定

```text
verdict:
  A-001 E2-pass  erofs root on LVM, ro
  A-004 E2-pass  A/B only; recovery UKI is v0.2 and was not tested
  A-006 E2-pass  /etc ext4 before PID1; machine-id stable across 5 reboots
  A-007 E2-pass  bless A; B +3 -> +0-3; repair +2 -> +10
  A-016 E2-pass  fstab comments only; findmnt and mount units show no duplicates
  A-017 E2-pass  vglv/root/etc/data injections all reach recovery
  A-018 E2-pass  /var and /home are btrfs subvolumes
  A-021 E2-pass  all five keel.fail values take effect
  A-023 E2-pass  ESP failure still boots and writes boot-ok; repair restores +10
```

未判定（保持 untested）：A-002（P1 systemd initrd）、A-005（真实
`vgcfgrestore`）、A-008（SSH）、A-010（2 GiB LV 余量）、A-012/A-013/A-014/
A-015/A-019/A-020/A-022/A-025。A-003/A-009/A-011/A-024 保持 doc-confirmed。

## 与设计不符 / 意外发现

- 持久 `default keel-b*`（或 EFI `LoaderEntryDefault`）会让 systemd-boot 在
  B 计数为 0 后仍继续选 B；A/B 更新应使用 oneshot，不能把新槽设成持久 default。
- `keel-boot-ok` 在槽已经 bless 成 `keel-a.efi` 后再次启动会打印
  `bless failed`（没有 counted 文件可 bless），但 marker 仍写入，unit 不失败。
- `df /`：erofs 镜像只有 32 MiB，`df` 显示 100% 是镜像大小，不是 LV 余量；
  A-010 需要另测。
- `partx -d` 的 `specified range <1:0>` 是无害的 best-effort 输出。
- recovery 树没有 `efibootmgr`；F-011 的 `efibootmgr -v` 验收项未覆盖。
- `mkinitrd.sh` 不设置 SOURCE_DATE_EPOCH 时两次一致，但与 Buildroot 构建
  产物不同；要用构建时的版本 epoch 重跑才能对上 manifest。A-08 的"两次一致"
  成立，跨环境一致仍需固定该变量。
- 测试装置在 D.5 早期遇到两个问题：`-kernel` 直启下 `bootctl set-default`
  报 "Not booted with a supported boot loader"，以及 EFI `LoaderEntryDefault`
  残留；最终 clean 序列已重跑，产品代码未改。

## 补记（2026-11-30）：稳态 bless 噪音

问题：`keel-boot-ok` 每次启动都无条件调用 `systemd-bless-boot good`；槽已经
bless 成 `keel-a.efi` 后没有 counted 文件可 bless，于是从第二次启动起每次都记
`bless failed`。修法：先确认 `/boot` 是否挂载，再看当前槽有没有
`keel-<slot>+*.efi`；ESP 未挂 -> `ESP not mounted; skipping bless`，已 bless ->
`slot <slot> already blessed`，只有存在 counted 文件才调用 bless；marker 始终写。

1. 连续三次正常启动，`journalctl -b -u keel-boot-ok.service`：

```text
boot 1: keel-boot-ok: blessed slot a
boot 2: keel-boot-ok: slot a already blessed
boot 3: keel-boot-ok: slot a already blessed
```

三次都写入 `boot-ok`，三次日志都没有 `bless failed`。

2. `keel.fail=esp` 启动：`/boot` 未挂，但仍写 marker。

```text
keel-boot-ok: ESP not mounted; skipping bless
keel-boot-ok: recorded slot=a boot_id=3ef27632-3f87-4e53-990b-401631a4d22a
findmnt /boot -> rc=1
```

3. 把 A 从 `keel-a.efi` 改回 `keel-a+10.efi` 后重启，重新走 bless：

```text
keel-boot-ok: blessed slot a
keel-boot-ok: recorded slot=a boot_id=9a9ecb18-14b5-4e34-9920-b55653d4d770
bootctl list: source /boot/EFI/Linux/keel-a.efi
```

同次日志没有 `bless failed`。
