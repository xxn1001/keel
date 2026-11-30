# 问题

> 状态：living index | 更新：2026-11-30
> 未定的问题不藏在聊天里；写进这里，决定后转 ADR 或 release 页并关闭。
> 目录名是 `questions/` 而不是 `open/`：**这里既有未定的也有已关闭的**，
> 状态看 front-matter 和下面这张表。

## 索引

| ID | 问题 | 阻塞 | 状态 |
|---|---|---|---|
| [Q-0001](Q-0001-podman-mode.md) | podman rootful/rootless、网络模式 | v0.4 打包项 | open |
| [Q-0002](Q-0002-disk-sizes.md) | 目标盘容量与精确尺寸 | F-011 / v0.3 | open |
| [Q-0003](Q-0003-buildroot-components.md) | Buildroot LTS/systemd-boot/ukify/LVM units | F-001/F-005 | closed |
| [Q-0004](Q-0004-rescue-usb.md) | USB rescue 内容/维护 | F-012 | open |
| [Q-0005](Q-0005-zram-generator.md) | zram generator vs 自写 unit | v0.3 打包项 | open |
| [Q-0006](Q-0006-etc-factory-merge.md) | `/etc` factory diff/合并流程 | F-004 | closed |
| [Q-0007](Q-0007-vfio-scope.md) | VFIO 范围/版本/设备 | future 配置项 | open |
| [Q-0008](Q-0008-data-fs.md) | data 分区 btrfs vs zfs | F-015 / v0.1 | open |
| [Q-0009](Q-0009-recovery-fallback.md) | 若做 P1，recovery fallback 的 unit 实现 | 无（等 Q-0011） | open |
| [Q-0010](Q-0010-image-build-harness.md) | 无 loop/root 时镜像怎么造、测试怎么起 | W-1 / v0.1 | closed |
| [Q-0011](Q-0011-initrd-p1.md) | P1（systemd initrd）是否值得做 | F-005 / v0.3 | open |
| [Q-0012](Q-0012-initrd-device-discovery.md) | 无 udev 时 initrd 怎么找分区（不能靠设备名） | F-005 / v0.1 | closed |
| [Q-0013](Q-0013-bless-point.md) | bless 的判定点：basic.target 太早 | F-003 / v0.2 | closed |
| [Q-0014](Q-0014-build-params.md) | 构建参数（JOBS/DL_DIR/O）怎么和宿主机解耦 | F-001 / v0.1 | closed |

## 规则

- 每个问题一个文件；`blocking` 写 feature/版本。
- 至少列 2 个选项 + 建议 + 决定 gate。
- 决定后：写 ADR（如果是架构决策）或更新 feature；把 Q 状态改 `closed`，链接 ADR。
- 不删除 Q；保留历史。
