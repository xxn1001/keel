# 现在

> 更新：2026-11-30 | **每个 PR 都要改这一页。**

## 版本

- **v0.1 已发布**：tag `v0.1`，commit `67dc202`。范围与验收见
  [`releases/v0.1/`](releases/v0.1)，端到端证据见
  [`evidence/2026-11-29-v01-acceptance.md`](evidence/2026-11-29-v01-acceptance.md)。
- **v0.2 在规划**：目标是"能自举"——同一台机器能完成安装与升级，之后才安排真机实战。

## 下一步（按顺序）

1. **文档重构**（进行中）：`design/` + `releases/` + `questions/` 就位，`features/` 瘦身。
2. **FHS 调整**：`/srv`、`/opt`、`/usr/local` → `/var/*`；`/media` → `/run/media`；
   `/mnt` 保留；安装器负责创建 `/var` 下的目标目录。
3. **声明式尺寸**：`board/common/install-defaults.mk` 做编译期默认，
   `build.local` 覆盖，CLI 参数最终决定；加 VG 容量校验。
4. **安装器 `--list`**：让"进 recovery shell 手动装"成为完整流程。
5. **更新器**：拆三个 PR——写非活动 LV / 切槽与 bless / `/etc` 三方合并。
6. 每次发版前：一轮[审计](audit/README.md) + 一轮验收。

## 还没定的

- **更新的传输通道**：v0.2 先用 U 盘（`LABEL=KEELPAYLOAD`），`sshd` 放 v0.3。
- **recovery 与 root 的版本漂移**：root 记录"需要的最低 recovery 版本"，
  不满足时 `keel-update` 拒绝升级并提示插 U 盘。
- **Q-0001**（podman 模式）、**Q-0007**（VFIO 范围）：决定 v0.4 / future 的打包方式。

## 已知缺口（不影响 v0.1 使用）

- 更新器不存在；recovery 自身的更新只能靠 U 盘。
- 镜像里没有 `sshd`（A-008 仍未验证）。
- `gdisk` 和 `BR2_TOOLCHAIN_BUILDROOT_CXX` 还在，安装器已不用 `sgdisk`，可以清掉。
