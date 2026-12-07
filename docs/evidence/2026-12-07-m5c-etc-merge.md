# M5c / 2026-12-07 / E2 (QEMU KVM x86_64)

branch: feat/etc-merge @ 35d6be9
build: r1 2026-12-07-35d6be9；r2 2026-12-07-35d6be9-dirty（临时改 `post-build.sh` 造新默认值，已撤回）
result: PASS

PR: #54 `feat(update): merge the new /etc baseline into the live etc LV`
契约：ADR-0017（含 2026-12-07 errata）+ F-003 §5.1a

执行：worker 在 CachyOS x86_64 + `/dev/kvm` 上跑，两次构建、两次安装/升级都用 M6 的 harness。

## A. 单元测试（不需要 root）

```text
 1 main rules           ok
 2 user-only file       ok
 3 new default          ok
 4 delete               ok
 5 no delete            ok
 6 directory delete     ok
 7 symlinks             ok
 8 old missing          ok
 9 idempotency          ok
10 dry-run              ok
11 mutant conflict      ok
12 A->B type conflict   ok
13 C absent             ok
tests/update: ok
```

维护者另做了一次独立复核（不在 worker 的套件里）：A 有 `same`/`mod`/`d/f`，B 都没有，
C 只改了 `mod`、目录里多一个 `extra` —— `same` 被删、`mod` 保留、`d` 整棵保留，
`--old` 指向不存在的目录时退出 0 且 C 不动。

## B. 两次构建的 E2

```text
r1：装盘、首启进 A（boot-ok slot=a）
    /etc/issue 追加一行用户内容；新增 /etc/user.conf
r2：临时在 post-build 里给 /etc/fstab 加一行 "keel-e2-r2"，重新构建（改动已撤回）

A 里：bootctl set-oneshot keel-update.efi -> 0
update 条目（两次重启之间无人工输入）：
  mount -t erofs -o ro /dev/system/root_a /mnt/old
  mount -t erofs -o ro /dev/system/root_b /mnt/new
  mount -t ext4  -o rw,noatime /dev/system/etc /mnt/etc
  stage: complete target=b
  update staged, rebooting into b

B（r2）：
  /etc/issue 里的用户行原样保留（getty 登录屏上能看到）
  /etc/user.conf 还在
  grep -c keel-e2-r2 /etc/fstab = 1        <- 新默认值生效
  merge.log:
    update fstab
    keep group / issue / machine-id / passwd / shadow / udev-hwdb
```

`/etc/user.conf` 没有日志行是对的：A、B 都没有、C 有，属于"用户自己加的"，保留且不记。

## C. 冲突 E2

```text
A：把同一行 fstab 改成用户内容，再走一次更新
B：/etc/fstab 是用户版本（grep -c keel-e2-r2 = 0）
   /var/lib/keel/etc-conflicts/fstab 存在，里面是 r2 的版本
   merge.log: conflict fstab
   第二次跑：keep fstab（已存过的相同冲突不重复写），仍幂等
```

## D. 测试与 lint

```text
tests/initrd, tests/installer, tests/boot, tests/tools, tests/update: ok
shellcheck / check-ascii / check-links: ok
```

## E. 留给审计

- E2 结束后 ESP 上出现过 `keel-b+9-1.efi`（boot-count 中间态残留）。
- 连续两次更新（A→B→A）没测；bless 重命名覆盖旧条目只有理论推导。
