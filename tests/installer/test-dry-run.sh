#!/bin/sh
# Dry-run plan checks for keel-install.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
# shellcheck source=/dev/null
. "$test_dir/../initrd/lib.sh"

test_tmp="${TMPDIR:-/tmp}/keel-test-installer.$$"
source_dir="${test_tmp}/source"
disk_64="${test_tmp}/disk64.raw"
disk_16="${test_tmp}/disk16.raw"
disk_8="${test_tmp}/disk8.raw"
disk_9217="${test_tmp}/disk9217.raw"
disk_9218="${test_tmp}/disk9218.raw"
out_file="${test_tmp}/stdout"
err_file="${test_tmp}/stderr"
test_status=0
test_out=
test_err=

mkdir -p "$source_dir"
trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM
for name in rootfs.erofs recovery.erofs; do
    dd if=/dev/zero of="$source_dir/$name" bs=1 count=1028 2>/dev/null
    printf '\342\341\365\340' | \
        dd of="$source_dir/$name" bs=1 seek=1024 conv=notrunc 2>/dev/null
done
printf 'MZ' > "$source_dir/keel-a.efi"
printf 'MZ' > "$source_dir/keel-b.efi"
printf 'MZ' > "$source_dir/keel-recovery.efi"
printf 'MZ' > "$source_dir/keel-update.efi"
{
    printf '%064d  1028  rootfs.erofs\n' 0
    printf '%064d  1028  recovery.erofs\n' 0
    printf '%064d  2  keel-a.efi\n' 0
    printf '%064d  2  keel-b.efi\n' 0
    printf '%064d  2  keel-recovery.efi\n' 0
    printf '%064d  2  keel-update.efi\n' 0
} > "$source_dir/manifest.txt"
truncate -s 64G "$disk_64"
truncate -s 16G "$disk_16"
truncate -s 8G "$disk_8"
truncate -s 9217M "$disk_9217"
truncate -s 9218M "$disk_9218"

bad_defaults="${test_tmp}/keel-install-bad-defaults"
${CC:-cc} -std=c99 -Wall -Wextra -Werror -I "$repo_dir/src/lib" \
    -DKEEL_DEFAULT_ETC_MB=-1 -o "$bad_defaults" \
    "$repo_dir/src/installer/main.c" "$repo_dir/src/lib/keel/proc.c" \
    "$repo_dir/src/lib/keel/fs.c" "$repo_dir/src/lib/keel/mount.c"

run_install() {
    test_status=0
    if "${KEEL_INSTALL_BIN}" "$@" >"$out_file" 2>"$err_file"; then
        test_status=0
    else
        test_status=$?
    fi
    test_out=$(cat "$out_file")
    test_err=$(cat "$err_file")
}

# A bad build-time default must be rejected by the same size checks.
test_status=0
if "$bad_defaults" --disk "$disk_64" --source "$source_dir" --dry-run \
    >"$out_file" 2>"$err_file"; then
    test_status=0
else
    test_status=$?
fi
test_err=$(cat "$err_file")
assert_status 2 "$test_status" "negative build default status"
assert_contains "$test_err" "invalid etc size" "negative build default message"

# Regular files are treated as 512-byte-sector devices by the dry-run path;
# this case also covers the logical-sector-size guard.
run_install --disk "$disk_64" --source "$source_dir" --dry-run
assert_status 0 "$test_status" "64 GiB dry-run status"
assert_contains "$test_out" \
    'start=2048, size=2097152, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="esp"' \
    "esp partition"
assert_contains "$test_out" \
    'start=2099200, size=2097152, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="recovery"' \
    "recovery partition"
assert_contains "$test_out" \
    'start=4196352, size=12582912, type=E6D6D379-F507-44C2-A23C-238F2A3DF928, name="system"' \
    "system partition"
assert_contains "$test_out" \
    'start=16779264, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="data"' \
    "data partition"
assert_contains "$test_out" \
    'gpt types: esp=EF00 recovery=8300 system=8E00 data=8300' \
    "partition type mapping"
assert_contains "$test_out" \
    'lvcreate --yes --name root_a -L 2048M system' "root_a LV"
assert_contains "$test_out" \
    'lvcreate --yes --name root_b -L 2048M system' "root_b LV"
assert_contains "$test_out" \
    'lvcreate --yes --name etc -L 1024M system' "etc LV"
assert_contains "$test_out" 'layout: esp start=1 size=1024 (MiB)' \
    "layout esp"
assert_contains "$test_out" 'layout: recovery start=1025 size=1024 (MiB)' \
    "layout recovery"
assert_contains "$test_out" 'layout: system start=2049 size=6144 (MiB)' \
    "layout system"
assert_contains "$test_out" 'layout: data start=8193 size=57342 (MiB)' \
    "layout data"
assert_contains "$test_out" \
    'layout: lvs root_a=2048 root_b=2048 etc=1024 (MiB)' "layout lvs"
assert_contains "$test_out" "rootfs.erofs -> /dev/system/root_a" \
    "root_a image write"
assert_contains "$test_out" "rootfs.erofs -> /dev/system/root_b" \
    "root_b image write"
assert_contains "$test_out" "recovery.erofs -> /dev/disk/by-partlabel/recovery" \
    "recovery image write"
assert_contains "$test_out" "mkfs.btrfs -f -L data" "data mkfs"
assert_contains "$test_out" "btrfs subvolume create /mnt/data/var" "var subvolume"
assert_contains "$test_out" "btrfs subvolume create /mnt/data/home" "home subvolume"
assert_contains "$test_out" \
    'plan: mkdir -p /mnt/var/srv (mode 0755)' "var srv dir"
assert_contains "$test_out" \
    'plan: mkdir -p /mnt/var/opt (mode 0755)' "var opt dir"
assert_contains "$test_out" \
    'plan: mkdir -p /mnt/var/usrlocal (mode 0755)' "var usrlocal dir"
assert_contains "$test_out" \
    'mkfs.vfat -F 32 -n KEELESP /dev/disk/by-partlabel/esp' "ESP mkfs"
assert_contains "$test_out" "keel-a.efi /mnt/esp/EFI/Linux/keel-a+10.efi" \
    "ESP keel-a copy"
assert_contains "$test_out" \
    "keel-recovery.efi /mnt/esp/EFI/Linux/keel-recovery.efi" \
    "ESP keel-recovery copy"
assert_contains "$test_out" \
    "keel-update.efi /mnt/esp/EFI/Linux/keel-update.efi" \
    "ESP keel-update copy"
assert_contains "$test_out" "default keel-a*" "ESP loader default"
assert_contains "$test_out" "bootctl --esp-path=/mnt/esp install" \
    "ESP bootctl install"
assert_contains "$test_out" "partitions=esp,recovery,system,data" "summary partitions"
assert_contains "$test_out" "lvs=root_a,root_b,etc" "summary LVs"

run_install --disk "$disk_8" --source "$source_dir" --dry-run
assert_status 2 "$test_status" "8 GiB disk status"
assert_contains "$test_err" "need 9218 MiB" "8 GiB message"

run_install --disk "$disk_9217" --source "$source_dir" --dry-run
assert_status 2 "$test_status" "9217 MiB boundary status"

run_install --disk "$disk_9218" --source "$source_dir" --dry-run
assert_status 0 "$test_status" "9218 MiB boundary status"
assert_contains "$test_out" 'layout: data start=8193 size=1024 (MiB)' \
    "9218 MiB data size"

run_install --disk "$disk_16" --source "$source_dir" --dry-run
assert_status 0 "$test_status" "16 GiB disk status"

run_install --disk "$disk_64" --source "$source_dir" --dry-run \
    --etc-size 512 --root-size 1536
assert_status 0 "$test_status" "etc/root override status"
assert_contains "$test_out" \
    'layout: lvs root_a=1536 root_b=1536 etc=512 (MiB)' \
    "etc/root override layout"
assert_contains "$test_out" \
    'lvcreate --yes --name root_a -L 1536M system' \
    "etc/root override root_a LV"
assert_contains "$test_out" \
    'lvcreate --yes --name etc -L 512M system' "etc/root override etc LV"

run_install --disk "$disk_64" --source "$source_dir" --dry-run \
    --esp-size 512 --recovery-size 512
assert_status 0 "$test_status" "partition override status"
assert_contains "$test_out" \
    'start=2048, size=1048576, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="esp"' \
    "partition override esp"
assert_contains "$test_out" \
    'start=1050624, size=1048576, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="recovery"' \
    "partition override recovery"
assert_contains "$test_out" \
    'start=2099200, size=12582912, type=E6D6D379-F507-44C2-A23C-238F2A3DF928, name="system"' \
    "partition override system"
assert_contains "$test_out" \
    'start=14682112, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="data"' \
    "partition override data"

run_install --disk "$disk_64" --source "$source_dir" --dry-run \
    --root-size 3000
assert_status 2 "$test_status" "VG fit status"
assert_contains "$test_err" \
    "system 6144 MiB cannot hold 2*3000 + 1024 MiB" "VG fit message"

run_install --disk "$disk_64" --source "$source_dir" --dry-run \
    --etc-size abc
assert_status 2 "$test_status" "non-numeric etc size status"
assert_contains "$test_err" "invalid --etc-size: abc" \
    "non-numeric etc size message"

mv "$source_dir/keel-b.efi" "$source_dir/keel-b.missing"
run_install --disk "$disk_64" --source "$source_dir" --dry-run
assert_status 2 "$test_status" "missing source status"
assert_contains "$test_err" "keel-b.efi" "missing source name"
mv "$source_dir/keel-b.missing" "$source_dir/keel-b.efi"

# A source tree without the recovery entry must fail validation before the
# plan prints anything, so nothing is written.
mv "$source_dir/keel-recovery.efi" "$source_dir/keel-recovery.missing"
run_install --disk "$disk_64" --source "$source_dir" --dry-run
assert_status 2 "$test_status" "missing recovery source status"
assert_contains "$test_err" "keel-recovery.efi" "missing recovery source name"
assert_empty "$test_out" "missing recovery source writes nothing"
mv "$source_dir/keel-recovery.missing" "$source_dir/keel-recovery.efi"

# A source tree without the update entry must fail the same way: exit 2,
# name the missing file, and print no plan.
mv "$source_dir/keel-update.efi" "$source_dir/keel-update.missing"
run_install --disk "$disk_64" --source "$source_dir" --dry-run
assert_status 2 "$test_status" "missing update source status"
assert_contains "$test_err" "keel-update.efi" "missing update source name"
assert_empty "$test_out" "missing update source writes nothing"
mv "$source_dir/keel-update.missing" "$source_dir/keel-update.efi"

printf 'not-a-pe' > "$source_dir/keel-a.efi"
run_install --disk "$disk_64" --source "$source_dir" --dry-run
assert_status 2 "$test_status" "bad UKI status"
assert_contains "$test_err" "not a usable image" "bad UKI message"
printf 'MZ' > "$source_dir/keel-a.efi"

truncate -s 1030 "$source_dir/rootfs.erofs"
run_install --disk "$disk_64" --source "$source_dir" --dry-run
assert_status 2 "$test_status" "manifest size status"
assert_contains "$test_err" "manifest size mismatch" "manifest size message"
truncate -s 1028 "$source_dir/rootfs.erofs"

run_install --source "$source_dir" --dry-run
assert_status 2 "$test_status" "missing disk status"
assert_contains "$test_err" "usage: keel-install" "missing disk usage"

run_install --disk "$disk_64" --source "$source_dir" --dry-run --bogus
assert_status 2 "$test_status" "unknown argument status"

run_install --disk "$disk_64" --source "$source_dir" --dry-run --timeout abc
assert_status 2 "$test_status" "bad timeout status"
assert_contains "$test_err" "invalid timeout" "bad timeout message"

run_install --disk "$disk_64" --source "$source_dir" --dry-run --timeout 0
assert_status 2 "$test_status" "zero timeout status"

test_finish "test-dry-run"
