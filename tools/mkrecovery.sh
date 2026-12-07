#!/bin/sh
# Assemble the recovery tree and emit both erofs and cpio forms.
set -eu

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
target_dir="${repo_dir}/out/target"
work_dir="${repo_dir}/out/recovery"
images_dir="${repo_dir}/out/images"
payload_dir="${KEEL_PAYLOAD_DIR:-${repo_dir}/out/payload}"
erofs_image="${payload_dir}/recovery.erofs"
cpio_image="${payload_dir}/recovery.cpio"

test -x "${target_dir}/bin/busybox" || {
    echo "mkrecovery: missing ${target_dir}/bin/busybox; run tools/build.sh first" >&2
    exit 1
}

find_tool() {
    for directory in sbin usr/sbin bin usr/bin; do
        if [ -f "${target_dir}/${directory}/$1" ]; then
            printf '%s\n' "${target_dir}/${directory}/$1"
            return 0
        fi
    done
    echo "mkrecovery: missing tool $1" >&2
    return 1
}

lvm=$(find_tool lvm)
dmsetup=$(find_tool dmsetup)
mkfs_erofs=$(find_tool mkfs.erofs)
mkfs_vfat=$(find_tool mkfs.vfat)
mkfs_ext4=$(find_tool mkfs.ext4)
mkfs_btrfs=$(find_tool mkfs.btrfs)
btrfs=$(find_tool btrfs)
e2fsck=$(find_tool e2fsck)
sgdisk=$(find_tool sgdisk)
sfdisk=$(find_tool sfdisk)
wipefs=$(find_tool wipefs)
partx=$(find_tool partx)
dump_erofs=$(find_tool dump.erofs)
blkid=$(find_tool blkid)
bootctl=$(find_tool bootctl)
lsblk=$(find_tool lsblk)
systemd_boot="${target_dir}/usr/lib/systemd/boot/efi/systemd-bootx64.efi"
test -f "${systemd_boot}" || {
    echo "mkrecovery: missing ${systemd_boot}" >&2
    exit 1
}

keel_install="${images_dir}/keel-install"
test -x "${keel_install}" || {
    echo "mkrecovery: missing ${keel_install}; run tools/build.sh first" >&2
    exit 1
}
keel_update="${images_dir}/keel-update"
test -x "${keel_update}" || {
    echo "mkrecovery: missing ${keel_update}; run tools/build.sh first" >&2
    exit 1
}

rm -rf "${work_dir}"
mkdir -p "${work_dir}/bin" "${work_dir}/sbin" "${work_dir}/lib"
mkdir -p "${work_dir}/etc/lvm/backup" "${work_dir}/etc/lvm/archive"
mkdir -p "${work_dir}/run/lvm" "${work_dir}/run/lock"
mkdir -p "${work_dir}/proc" "${work_dir}/sys" "${work_dir}/dev" "${work_dir}/tmp"
mkdir -p "${work_dir}/mnt"
mkdir -p "${work_dir}/usr/lib"
ln -s lib "${work_dir}/lib64"
mkdir -p "${payload_dir}"

install -m 0755 "${repo_dir}/board/common/recovery/init" "${work_dir}/sbin/init"
ln -s sbin/init "${work_dir}/init"
install -m 0644 "${repo_dir}/board/common/initrd/lib/discover.sh" "${work_dir}/lib/discover.sh"
install -m 0755 "${repo_dir}/board/common/recovery/keel-discover" "${work_dir}/sbin/keel-discover"
install -D -m 0644 "${systemd_boot}" \
    "${work_dir}/usr/lib/systemd/boot/efi/systemd-bootx64.efi"
install -m 0644 "${target_dir}/usr/lib/os-release" "${work_dir}/etc/os-release"

python3 "${repo_dir}/tools/lib/collect-deps.py" \
    "${target_dir}" "${work_dir}/bin" "${work_dir}/lib" \
    "${target_dir}/bin/busybox"
python3 "${repo_dir}/tools/lib/collect-deps.py" \
    "${target_dir}" "${work_dir}/sbin" "${work_dir}/lib" \
    "${lvm}" "${dmsetup}" "${mkfs_erofs}" "${mkfs_vfat}" \
    "${mkfs_ext4}" "${mkfs_btrfs}" "${btrfs}" "${e2fsck}" "${sgdisk}" \
    "${sfdisk}" "${wipefs}" "${partx}" "${dump_erofs}" "${blkid}" \
    "${keel_install}"
python3 "${repo_dir}/tools/lib/collect-deps.py" \
    "${target_dir}" "${work_dir}/usr/bin" "${work_dir}/lib" "${bootctl}"
python3 "${repo_dir}/tools/lib/collect-deps.py" \
    "${target_dir}" "${work_dir}/sbin" "${work_dir}/lib" \
    "${keel_update}" "${lsblk}"

"${work_dir}/lib/ld-linux-x86-64.so.2" --library-path "${work_dir}/lib" \
    "${work_dir}/bin/busybox" --install -s "${work_dir}/bin"
for link in "${work_dir}"/bin/*; do
    [ -L "${link}" ] && ln -sfn busybox "${link}"
done
for applet in mount dmesg; do
    [ -e "${work_dir}/bin/${applet}" ] || {
        echo "mkrecovery: busybox applet ${applet} missing" >&2
        exit 1
    }
done

for applet in pvcreate vgcreate lvcreate vgchange vgmknodes vgcfgrestore \
    vgcfgbackup lvs pvs vgs pvscan lvscan; do
    ln -sfn lvm "${work_dir}/sbin/${applet}"
done
ln -sfn e2fsck "${work_dir}/sbin/fsck.ext4"

cat > "${work_dir}/etc/lvm/lvm.conf" <<'EOF'
activation {
    udev_sync = 0
    udev_rules = 0
}
devices {
    dir = "/dev"
}
EOF

host_mkfs_erofs="${repo_dir}/out/host/bin/mkfs.erofs"
if [ ! -x "${host_mkfs_erofs}" ]; then
    host_mkfs_erofs=$(command -v mkfs.erofs || true)
fi
[ -n "${host_mkfs_erofs}" ] || {
    echo "mkrecovery: mkfs.erofs not found on host" >&2
    exit 1
}

cpio_newc() {
    directory=$1
    output=$2
    tmp="${output}.tmp"
    cpio_repro=
    rm -f "${tmp}"
    find "${directory}" -exec \
        touch -h -d "@${SOURCE_DATE_EPOCH:-0}" {} +
    if LC_ALL=C cpio --help 2>&1 | grep -q -- '--reproducible'; then
        cpio_repro=--reproducible
    fi
    if cpio --help 2>&1 | grep -q -- '--owner'; then
        (cd "${directory}" && find . -print0 | LC_ALL=C sort -z | \
            LC_ALL=C cpio --null -o -H newc --owner=0:0 ${cpio_repro} \
            > "${tmp}")
    elif [ -x "${repo_dir}/out/host/bin/fakeroot" ]; then
        (cd "${directory}" && \
            "${repo_dir}/out/host/bin/fakeroot" -- sh -c \
            "chown -R 0:0 . && find . -print0 | LC_ALL=C sort -z | \
            cpio --null -o -H newc ${cpio_repro}" > "${tmp}")
    else
        echo "mkrecovery: cpio lacks --owner and fakeroot is unavailable" >&2
        exit 1
    fi
    mv "${tmp}" "${output}"
}

erofs_tmp="${erofs_image}.tmp.$$"
rm -f "${erofs_tmp}"
source_date=${SOURCE_DATE_EPOCH:-0}
if ! "${host_mkfs_erofs}" -T "${source_date}" \
    -U 00000000-0000-0000-0000-000000000000 \
    --all-root "${erofs_tmp}" "${work_dir}"; then
    rm -f "${erofs_tmp}"
    echo "mkrecovery: mkfs.erofs failed" >&2
    exit 1
fi
mv "${erofs_tmp}" "${erofs_image}"
cpio_newc "${work_dir}" "${cpio_image}"
printf 'mkrecovery: %s %s\n' "${erofs_image}" "${cpio_image}"
