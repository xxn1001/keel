# M1 / 2026-12-04 / E2 (QEMU KVM x86_64)

branch: build/artifact-layout @ 93bae66
build: buildroot 2025.02.19, defconfig keel_qemu_x86_64_defconfig
result: PASS

PR: #38 `build(artifacts): split images, payload, and releases`
契约：[`releases/v0.2/design.md`](../releases/v0.2/design.md) §5

执行：worker 在 CachyOS x86_64 + `/dev/kvm` 上跑。串口与安装日志在
`out/qemu-install/{install,boot}.log`；本文件按 PR 回报整理，命令和输出保持原样。

## A. 布局

一次 `tools/build.sh` 之后：

```text
images=3 payload=10 release=10
out/images:  bzImage, keel-install, rootfs.erofs
out/payload: bzImage initrd.cpio keel-a.efi keel-b.efi keel-install
             manifest.txt recovery.cpio recovery.erofs release.txt rootfs.erofs
out/releases/2026-12-04-93bae66: 同样的 10 个名字，link count 2，全部 -ef payload
```

`release.txt`：

```text
build-id=24913e0df80f
version=0.1
commit=93bae66
date=2026-12-04T09:20:24Z
```

`build-id` == `sha256sum out/payload/manifest.txt | cut -c1-12`；manifest 8 条，
在 release 目录里 `sha256sum -c` 全 OK。

## B. 第二次构建

同一棵树再跑 `tools/build.sh`，rc=0，8 s（空转 make 本身 10 s，post-image 每次
`make` 都会重跑）：id 仍是 `2026-12-04-93bae66`，manifest 的 sha256 不变，
8 条全 OK，10 个 release 文件仍 `-ef` payload。

## C. 撞名与不可变

```text
append x to out/images/keel-install (49256 -> 49257)
post-image -> out/releases/2026-12-04-93bae66-2b9fe2f40fb4
旧 release 的 sha256 列表：未变
restore file, rm fake dir, post-image -> out/releases/2026-12-04-93bae66
```

## D. 安装回归（gate 第 1 条）

64 GiB 空 virtio 盘 + 2 GiB vfat（label `KEELPAYLOAD`，内容是
`cp -L out/releases/<id>/*`）；`bzImage` + `payload/recovery.cpio` 启动，cmdline
`keel.mode=install keel.install.disk=/dev/vda keel.install.source=/mnt/usb`。

```text
keel-install: complete ... bytes=88453120
keel: install finished, reboot to continue
...
keel login:
```

## E. 测试与 lint

```text
tests/initrd     rc=0
tests/installer  rc=0
tests/boot       rc=0
tests/tools      rc=0   (含 test-artifacts: 3/10/10、manifest、release.txt、date)
shellcheck -s sh tools/*.sh tools/qemu/*.sh board/qemu/x86_64/*.sh tests/*/*.sh  rc=0
tools/check-ascii.sh  ok
tools/check-links.sh  ok
```

## F. 迁移

v0.1 的旧 `out/images`（`rootfs.cpio`、`initrd.cpio`、`recovery.*`、`keel-*.efi`、
`manifest.txt`）由 post-image 清掉；`rootfs.cpio` 只在 `.config` 里还开着
`BR2_TARGET_ROOTFS_CPIO=y` 时保留。不需要手工迁移。
