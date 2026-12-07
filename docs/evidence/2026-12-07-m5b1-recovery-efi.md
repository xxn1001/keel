# M5b-1 / 2026-12-07 / E2 (QEMU KVM x86_64)

branch: feat/recovery-efi @ 03e9e65
build: 2026-12-07-03e9e65
result: PASS

PR: #50 `feat(installer): add the recovery UKI to the payload and ESP`
契约：本轮由维护者指定（M5b 的第一半），文档在 PR 之后补

执行：worker 在 CachyOS x86_64 + `/dev/kvm` 上跑，装盘与启动用 M6 的 harness。
本文件按 PR 回报整理。

## A. 产物

```text
out/images 4   out/payload 11   manifest 9   out/releases/<id> 11

sha256 payload/keel-recovery.efi = 4e0e14f1...
release 里同一文件                = 4e0e14f1...
strings | grep -c 'root=/dev/system' = 0
.cmdline = console=tty0 console=ttyS0,115200 panic=-1   (42 bytes)
.initrd  = out/payload/recovery.cpio                     (21526016 bytes)
```

## B. 安装

```text
dry-run 正常： cp -a .../keel-recovery.efi /mnt/esp/EFI/Linux/keel-recovery.efi
10 文件的老载荷：rc=2，stdout 0 字节，missing source file: .../keel-recovery.efi
老载荷真实安装：安装前后盘上字节完全一致（在写盘之前就拒绝）
```

首启之前 ESP 上：

```text
keel-a+10.efi  keel-b+10.efi  keel-recovery.efi
```

## C. 从运行中的系统进 recovery

```text
(bootctl list) id keel-recovery.efi, source /boot//EFI/Linux/keel-recovery.efi
bootctl set-oneshot keel-recovery.efi   -> rc=0
reboot（同一份 OVMF vars）
~ # cat /proc/cmdline
console=tty0 console=ttyS0,115200 panic=-1
~ # ls /dev/system
ls: /dev/system: No such file or directory
~ # findmnt -no FSTYPE /
rootfs
```

cmdline 里没有 `root=`、`/dev/system` 不存在、`/` 是 rootfs：证明它没有去碰 LVM，
是真的进了 RAM 里的 recovery。

## D. 测试

```text
tests/initrd, tests/installer, tests/boot, tests/tools, tests/update: ok
shellcheck / check-ascii / check-links: ok
```

`test-mkuki.sh` 用一个假的 `ukify` 捕获参数，验证 `--cmdline` 覆盖 `--root`、
`--initrd` 换路径、两者都不给要报错；`test-artifacts.sh` 校验 11/9/11；
`test-dry-run.sh` 覆盖 5 个 source 文件与缺 recovery UKI 的 exit 2。
