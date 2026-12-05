#!/bin/sh
# Boot the assembled UKI through OVMF and systemd-boot on a scratch ESP.
#
# This is a test harness, not part of the installer. It writes only under
# out/qemu/ and expects the artifacts produced by tools/build.sh.
set -eu

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
# shellcheck source=/dev/null
. "$repo_dir/tools/lib/log.sh"
# shellcheck source=/dev/null
. "$repo_dir/tools/lib/qemu.sh"
log_init run-uki-smoke
command -v python3 >/dev/null 2>&1 || log_die "missing tool: python3"

images_dir="${repo_dir}/out/images"
payload_dir="${repo_dir}/out/payload"
work_dir="${repo_dir}/out/qemu"
esp_image="${work_dir}/esp.img"
empty_disk="${work_dir}/empty.raw"
serial_log="${work_dir}/serial.log"
systemd_boot="${repo_dir}/out/target/usr/lib/systemd/boot/efi/systemd-bootx64.efi"
boot_timeout=${KEEL_QEMU_TIMEOUT:-180}

test -f "${images_dir}/bzImage" || \
    log_die "missing ${images_dir}/bzImage; run tools/build.sh"
for name in initrd.cpio keel-a.efi; do
    test -f "${payload_dir}/${name}" || \
        log_die "missing ${payload_dir}/${name}; run tools/build.sh"
done
test -f "$systemd_boot" || log_die "missing systemd-boot; run tools/build.sh"
qemu_find_ovmf || \
    log_die "OVMF not found; set KEEL_OVMF_CODE and KEEL_OVMF_VARS"

rm -rf "$work_dir"
mkdir -p "$work_dir"

"${repo_dir}/tools/qemu/mk-esp.sh" --output "$esp_image" \
    --systemd-boot "$systemd_boot" \
    --uki "keel-a.efi=${payload_dir}/keel-a.efi"
"${repo_dir}/tools/qemu/mk-disk.sh" --size 64M --output "$empty_disk"

python3 "${repo_dir}/tools/qemu/run-qemu.py" --serial "$serial_log" \
    --expect 'Boot in [0-9] s.' \
    --expect 'keel2 v0.1' \
    --expect 'Linux version' \
    --expect 'Command line: root=/dev/system/root_a ro rootfstype=erofs' \
    --expect 'Run /init as init process' \
    --expect 'keel: discover: timed out after 30s' \
    --expect 'keel: error: partition discovery failed; dropping to shell' \
    --expect '~ #' \
    --timeout "$boot_timeout" \
    --accel auto \
    --esp "$esp_image" \
    --disk "$empty_disk" \
    --ovmf-code "$QEMU_OVMF_CODE" \
    --ovmf-vars "$QEMU_OVMF_VARS" || \
    log_die "serial expectations failed; see $serial_log and $serial_log.qemu.log"

log_info "ok (accel=auto, log=${serial_log})"
