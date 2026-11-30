# keel2

A minimal, self-built Linux system for a **headless server**:

- **erofs read-only root**, A/B on two LVM LVs in the `system` VG.
- **system VG** for root A/B and `/etc` (thick LVs).
- **data partition** for `/var` and `/home` (btrfs subvolumes).
- **physical recovery partition** for LVM/root/etc/data failures. It also carries the
  installer and the updater, so the running system has no tool that can rewrite its own root.
- **systemd** as the only init; the initrd is a BusyBox script (a systemd initrd is under
  evaluation, not planned).
- **Buildroot LTS** as the build system; no mkosi, no nix, no distro package manager on the host.
- **Compiled updater** (`keel-update`), no shell state machine; runs from recovery, not from the
  running system.
- **podman** for userland software (later); VFIO is a future feature.

**Status: v0.1 released** (tag `v0.1`). It installs from a recovery environment, boots
through UEFI → systemd-boot → UKI → initrd, runs from an erofs root on LVM, and falls back
to recovery when the storage stack fails. **There is no updater yet** — that is v0.2.

Current state, what is in flight and what is blocked: [`docs/now.md`](docs/now.md).

## Start here

Read [`docs/README.md`](docs/README.md) for the document map and reading order.

## Document language

- Documents are written in Chinese.
- **Source code, comments, logs, error messages, unit descriptions, commit messages, file names, paths, usernames, hostnames, kernel cmdline, and config keys are English ASCII.**
- See [`docs/conventions.md`](docs/conventions.md) for the exact rules and the `tools/check-ascii.sh` check.

## Status

| Area | Status |
|---|---|
| Documentation framework | living docs (`docs/design`, `features`, `questions`) + per-release artifacts (`docs/releases`) |
| Collaboration rules | workflow / testing / ci defined; **no CI workflows exist yet** |
| Buildroot base | v0.1: builds from a clean tree in ~18 min |
| Bootable image in QEMU | v0.1: install + boot verified end to end (E2) |
| A/B update / rollback | counting, bless and repair exist; **the updater does not** (v0.2) |
| Installer / rescue | v0.1: non-interactive installer in recovery, recovery shell usable |
| podman / VFIO | future |
