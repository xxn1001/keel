# 现在

> 更新：2026-12-04 | **每个 PR 都要改这一页。**

## 版本

- **v0.1 已发布**：tag `v0.1`，commit `67dc202`。范围与验收见
  [`releases/v0.1/`](releases/v0.1)，端到端证据见
  [`evidence/2026-11-29-v01-acceptance.md`](evidence/2026-11-29-v01-acceptance.md)。
- **v0.2 进行中**：目标是自举——装、升、退都能在同一台机器上完成。
  范围、工作项与 gate 见 [`releases/v0.2/design.md`](releases/v0.2/design.md)。
  **M1 已完成**：产物分 `images` / `payload` / `releases/<id>` 三层，
  `--source` 指 `releases/<id>`（证据 [`evidence/2026-12-04-m1-artifacts.md`](evidence/2026-12-04-m1-artifacts.md)）。
  **M2 已完成**：`/srv` `/opt` `/usr/local` 指到 `/var`，`/media` 指到 `/run/media`，
  `/mnt` 保留为目录（证据 [`evidence/2026-12-04-m2-fhs.md`](evidence/2026-12-04-m2-fhs.md)）。
  **M6 已完成**：`tools/qemu/` 的介质构造与 QEMU 驱动可复用，`run-uki-smoke.sh` 重写其上
  （证据 [`evidence/2026-12-04-m6-harness.md`](evidence/2026-12-04-m6-harness.md)）。
  **M3 已完成**：六个体积参数一处声明、`build.local` 与 `--*-size` 两级覆盖，
  校验在写盘之前（证据 [`evidence/2026-12-05-m3-sizes.md`](evidence/2026-12-05-m3-sizes.md)）。
  **M5a 已完成**：`keel-update stage` 写非活动 root LV 和 UKI，不碰引导条目；
  recovery 树同时带上 `lsblk`（证据 [`evidence/2026-12-07-m5a-stage.md`](evidence/2026-12-07-m5a-stage.md)）。
  **M5b-1 已完成**：ESP 上有 `keel-recovery.efi`（kernel + `recovery.cpio`，无 `root=`），
  运行中的系统能 `bootctl set-oneshot` 进 recovery
  （证据 [`evidence/2026-12-07-m5b1-recovery-efi.md`](evidence/2026-12-07-m5b1-recovery-efi.md)）。
  **M5b-2 已完成**：`keel-update.efi` 进 update 模式，recovery 自动 stage、切到新槽、重启，
  失败留在 shell；gate 第 2 条的完整链路在 QEMU 上跑通
  （证据 [`evidence/2026-12-07-m5b2-switch.md`](evidence/2026-12-07-m5b2-switch.md)）。

## 下一步

**M5c `/etc` 三方合并**（ADR-0017 的规则表；唯一会删 `/etc` 文件的代码路径），
之后 M7 审计 + 验收（含真机 gate 第 6 条）。
顺序与依赖只在 [`releases/v0.2/design.md`](releases/v0.2/design.md) §4 维护。

## 还没定的

- **更新的传输通道**：v0.2 先用 U 盘（`LABEL=KEELPAYLOAD`），`sshd` 放 v0.3。
- **recovery 与 root 的版本漂移**：root 记录"需要的最低 recovery 版本"，
  不满足时 `keel-update` 拒绝升级并提示插 U 盘。
- **Q-0001**（podman 模式）、**Q-0007**（VFIO 范围）：决定 v0.4 / future 的打包方式。

## 已知缺口（不影响 v0.1 使用）

- 更新器不存在；recovery 自身的更新只能靠 U 盘。
- 镜像里没有 `sshd`（A-008 仍未验证）。
- `gdisk` 和 `BR2_TOOLCHAIN_BUILDROOT_CXX` 还在，安装器已不用 `sgdisk`，可以清掉。
