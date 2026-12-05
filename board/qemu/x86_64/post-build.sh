#!/bin/sh
# Buildroot post-build hook for keel2 W-0.
set -eu

target_dir=$1

# Buildroot generates /usr/lib/os-release with NAME=Buildroot; replace it.
cat > "${target_dir}/usr/lib/os-release" <<'EOF'
NAME="keel2"
ID=keel2
VERSION="0.1"
VERSION_ID="0.1"
PRETTY_NAME="keel2 v0.1"
EOF
ln -sf ../usr/lib/os-release "${target_dir}/etc/os-release"

# The W-0 root is an initramfs. Critical mounts are not persistent yet.
cat > "${target_dir}/etc/fstab" <<'EOF'
# keel2 W-0: root is an initramfs; no persistent mounts yet.
EOF

# Do not ship a machine identity. systemd generates this on first boot.
: > "${target_dir}/etc/machine-id"

# Root's home is on the data filesystem's home subvolume, not on the
# read-only erofs root.
sed -i 's|^root:x:0:0:root:/root:|root:x:0:0:root:/home/root:|' \
    "${target_dir}/etc/passwd"

# Do not carry a build host's shell history or keys into the image.
rm -rf "${target_dir}/root"
install -d -m 0700 "${target_dir}/root"

# The root filesystem is read-only erofs: point the writable FHS trees at
# /var (data subvolume) and /run (tmpfs). Absolute targets, as in Fedora.
rm -rf "${target_dir:?}/srv"
ln -sfn /var/srv "${target_dir}/srv"
rm -rf "${target_dir:?}/opt"
ln -sfn /var/opt "${target_dir}/opt"
rm -rf "${target_dir:?}/usr/local"
ln -sfn /var/usrlocal "${target_dir}/usr/local"
rm -rf "${target_dir:?}/media"
ln -sfn /run/media "${target_dir}/media"

# /mnt stays a plain empty directory: FHS requires it, and a mount does not
# need a writable parent directory.
rm -rf "${target_dir:?}/mnt"
install -d -m 0755 "${target_dir}/mnt"

# Keep a structured factory baseline for future three-way merges. This must
# run after the edits above. The relative symlinks intentionally stay as they
# are; compare the baseline without dereferencing links.
rm -rf "${target_dir}/usr/etc"
cp -a "${target_dir}/etc" "${target_dir}/usr/etc"
