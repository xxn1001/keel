#!/bin/sh
# Exercise the QEMU harness tools without KVM or a real boot.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_dir=$(CDPATH='' cd -- "$test_dir/../.." && pwd)
# shellcheck source=/dev/null
. "$test_dir/../initrd/lib.sh"

qemu_dir="$repo_dir/tools/qemu"
lib_dir="$repo_dir/tools/lib"
test_tmp="${TMPDIR:-/tmp}/keel-test-qemu-tools.$$"
trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM
mkdir -p "$test_tmp"

for tool in truncate mkfs.vfat mmd mcopy mdir python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "test-qemu-tools: missing tool: $tool" >&2
        exit 1
    fi
done

status=0
run() {
    if "$@" > "$test_tmp/out" 2> "$test_tmp/err"; then
        status=0
    else
        status=$?
    fi
}

# --help exits 0 and bad arguments exit 2.
for tool in mk-disk.sh mk-payload.sh mk-esp.sh; do
    run sh "$qemu_dir/$tool" --help
    assert_status 0 "$status" "$tool --help"
    assert_contains "$(cat "$test_tmp/out")" "usage:" "$tool --help output"
    run sh "$qemu_dir/$tool"
    assert_status 2 "$status" "$tool without arguments"
done

run python3 "$qemu_dir/run-qemu.py" --help
assert_status 0 "$status" "run-qemu.py --help"
assert_contains "$(cat "$test_tmp/out")" "usage:" "run-qemu.py --help output"
run python3 "$qemu_dir/run-qemu.py"
assert_status 2 "$status" "run-qemu.py without arguments"

# mk-disk creates a sparse 64M image and refuses to overwrite by default.
disk="$test_tmp/disk.raw"
run sh "$qemu_dir/mk-disk.sh" --size 64M --output "$disk"
assert_status 0 "$status" "mk-disk 64M"
assert_eq "mk-disk: $disk 64M" "$(cat "$test_tmp/out")" "mk-disk output"
assert_eq "67108864" "$(stat -c %s "$disk")" "mk-disk size"
disk_kib=$(du -k "$disk" | cut -f1)
if [ "$disk_kib" -ge 65536 ]; then
    test_fail "mk-disk image is not sparse: $disk_kib KiB allocated"
fi

printf 'keep\n' > "$test_tmp/existing.raw"
run sh "$qemu_dir/mk-disk.sh" --size 64M --output "$test_tmp/existing.raw"
assert_status 2 "$status" "mk-disk existing output without --force"
assert_eq "keep" "$(cat "$test_tmp/existing.raw")" \
    "mk-disk must not modify an existing output"
run sh "$qemu_dir/mk-disk.sh" --size 64M --output "$test_tmp/existing.raw" \
    --force
assert_status 0 "$status" "mk-disk --force"
assert_eq "67108864" "$(stat -c %s "$test_tmp/existing.raw")" \
    "mk-disk --force size"

mkdir -p "$test_tmp/bin-no-truncate"
ln -sf "$(command -v dirname)" "$test_tmp/bin-no-truncate/dirname"
run env PATH="$test_tmp/bin-no-truncate" /bin/sh "$qemu_dir/mk-disk.sh" \
    --size 64M --output "$test_tmp/no-truncate.raw"
assert_status 1 "$status" "mk-disk missing truncate"
assert_contains "$(cat "$test_tmp/err")" "missing tool: truncate" \
    "mk-disk missing-tool message"
assert_not_exists "$test_tmp/no-truncate.raw" "mk-disk missing-tool residue"

# mk-payload copies every top-level regular file, including hardlinks.
payload_src="$test_tmp/payload-src"
mkdir -p "$payload_src"
for name in manifest.txt rootfs.erofs recovery.erofs keel-a.efi keel-b.efi \
    bzImage initrd.cpio keel-install release.txt; do
    printf '%s\n' "$name" > "$payload_src/$name"
done
ln "$payload_src/initrd.cpio" "$payload_src/recovery.cpio"

payload="$test_tmp/payload.img"
payload_names='manifest.txt rootfs.erofs recovery.erofs keel-a.efi keel-b.efi
bzImage initrd.cpio recovery.cpio keel-install release.txt'
run sh "$qemu_dir/mk-payload.sh" --source "$payload_src" --output "$payload"
assert_status 0 "$status" "mk-payload"
assert_eq "mk-payload: $payload" "$(cat "$test_tmp/out")" "mk-payload output"
payload_listing=$(mdir -b -i "$payload" ::/)
for name in $payload_names; do
    assert_contains "$payload_listing" "::/$name" "payload entry $name"
done

run sh "$qemu_dir/mk-payload.sh" --source "$payload_src" --output "$payload"
assert_status 2 "$status" "mk-payload existing output without --force"

# A name mcopy cannot store must fail, not report a partial payload.
payload_bad='bad:name'
printf 'x\n' > "$payload_src/$payload_bad"
run sh "$qemu_dir/mk-payload.sh" --source "$payload_src" \
    --output "$test_tmp/bad-payload.img"
assert_status 1 "$status" "mk-payload mcopy failure"
assert_not_exists "$test_tmp/bad-payload.img" "mk-payload failure residue"
rm -f "$payload_src/$payload_bad"

run sh "$qemu_dir/mk-payload.sh" --source "$payload_src" \
    --output "$test_tmp/bad-label.img" --label TOOLONGLABEL
assert_status 2 "$status" "mk-payload rejects an over-long label"
assert_not_exists "$test_tmp/bad-label.img" "bad-label residue"

# mk-esp installs systemd-boot, the UKI, and the default loader.conf.
boot_bin="$test_tmp/systemd-boot.efi"
uki="$test_tmp/keel-a.efi"
printf 'boot\n' > "$boot_bin"
printf 'uki\n' > "$uki"
esp="$test_tmp/esp.img"
run sh "$qemu_dir/mk-esp.sh" --output "$esp" --systemd-boot "$boot_bin" \
    --uki "keel-a.efi=$uki"
assert_status 0 "$status" "mk-esp"
assert_eq "mk-esp: $esp" "$(cat "$test_tmp/out")" "mk-esp output"
esp_listing=$(mdir -b -i "$esp" ::/EFI/BOOT ::/EFI/Linux ::/loader)
assert_contains "$esp_listing" "::/EFI/BOOT/BOOTX64.EFI" "ESP boot entry"
assert_contains "$esp_listing" "::/EFI/Linux/keel-a.efi" "ESP UKI"
assert_contains "$esp_listing" "::/loader/loader.conf" "ESP loader.conf"
assert_eq "$(printf 'default keel-a\ntimeout 3')" \
    "$(mcopy -i "$esp" ::/loader/loader.conf -)" "default loader.conf"

run sh "$qemu_dir/mk-esp.sh" --output "$esp" --systemd-boot "$boot_bin" \
    --uki "keel-a.efi=$uki"
assert_status 2 "$status" "mk-esp existing output without --force"

esp_custom="$test_tmp/esp-custom.img"
run sh "$qemu_dir/mk-esp.sh" --output "$esp_custom" \
    --systemd-boot "$boot_bin" --uki "keel-a.efi=$uki" \
    --loader-conf 'default keel-b'
assert_status 0 "$status" "mk-esp --loader-conf"
assert_eq "default keel-b" \
    "$(mcopy -i "$esp_custom" ::/loader/loader.conf -)" "custom loader.conf"

run sh "$qemu_dir/mk-esp.sh" --output "$test_tmp/bad-name.img" \
    --systemd-boot "$boot_bin" --uki "bad/name=$uki"
assert_status 2 "$status" "mk-esp rejects a UKI name with a slash"

esp_force="$test_tmp/esp-force.img"
run sh "$qemu_dir/mk-esp.sh" --output "$esp_force" \
    --systemd-boot "$boot_bin" --uki "keel-a.efi=$uki"
assert_status 0 "$status" "mk-esp force fixture"
force_hash=$(sha256sum "$esp_force" | cut -d' ' -f1)
truncate -s 65M "$test_tmp/big-uki.efi"
run sh "$qemu_dir/mk-esp.sh" --output "$esp_force" --force \
    --systemd-boot "$boot_bin" --uki "keel-a.efi=$test_tmp/big-uki.efi"
assert_status 1 "$status" "mk-esp oversized UKI failure"
assert_eq "$force_hash" "$(sha256sum "$esp_force" | cut -d' ' -f1)" \
    "mk-esp failure preserves the old image"
assert_contains "$(mdir -b -i "$esp_force" ::/EFI/Linux)" "keel-a.efi" \
    "mk-esp old UKI survives"
rm -f "$test_tmp/big-uki.efi"

esp_long=$(python3 -c 'print("c" * 300 + ".efi")')
run sh "$qemu_dir/mk-esp.sh" --output "$test_tmp/long-name.img" \
    --systemd-boot "$boot_bin" --uki "$esp_long=$uki"
assert_status 2 "$status" "mk-esp rejects an over-long UKI name"
assert_not_exists "$test_tmp/long-name.img" "long-name residue"

# run-qemu.py --dry-run prints the command and touches nothing.
serial="$test_tmp/serial.log"
disk_one="$test_tmp/disk-one.raw"
disk_two="$test_tmp/disk-two.raw"
ovmf_code="$test_tmp/OVMF_CODE.fd"
ovmf_vars="$test_tmp/OVMF_VARS.fd"
: > "$ovmf_code"
: > "$ovmf_vars"

run python3 "$qemu_dir/run-qemu.py" --serial "$serial" --esp "$esp" \
    --disk "$disk_one" --disk "$disk_two" \
    --ovmf-code "$ovmf_code" --ovmf-vars "$ovmf_vars" \
    --expect test --dry-run
assert_status 0 "$status" "run-qemu.py --dry-run with an ESP"
dry_run=$(cat "$test_tmp/out")
assert_contains "$dry_run" "-serial" "dry-run serial option"
assert_contains "$dry_run" "$serial" "dry-run serial path"
assert_contains "$dry_run" "$esp" "dry-run ESP path"
assert_contains "$dry_run" "$disk_one" "dry-run first disk"
assert_contains "$dry_run" "$disk_two" "dry-run second disk"
assert_not_exists "$serial" "dry-run must not create the serial file"

# A disk-only boot uses OVMF and pflash; both drives must appear.
run python3 "$qemu_dir/run-qemu.py" --serial "$serial" \
    --disk "$disk_one" --disk "$disk_two" \
    --ovmf-code "$ovmf_code" --ovmf-vars "$ovmf_vars" \
    --expect test --dry-run
assert_status 0 "$status" "run-qemu.py --dry-run disk-only"
disk_only=$(cat "$test_tmp/out")
pflash_count=$(printf '%s\n' "$disk_only" | grep -o 'if=pflash' | wc -l)
assert_eq "2" "$pflash_count" "disk-only dry-run pflash drives"
assert_contains "$disk_only" "$ovmf_code" "disk-only dry-run OVMF code"
assert_contains "$disk_only" "$ovmf_vars" "disk-only dry-run OVMF vars"
assert_contains "$disk_only" "$disk_one" "disk-only dry-run first disk"
assert_contains "$disk_only" "$disk_two" "disk-only dry-run second disk"

run python3 "$qemu_dir/run-qemu.py" --serial "$serial" \
    --disk "$disk_one" --expect test --dry-run
case "$status" in
    0)
        assert_contains "$(cat "$test_tmp/out")" "if=pflash" \
            "disk-only auto OVMF pflash"
        ;;
    1) ;;
    *)
        test_fail "disk-only dry-run without explicit OVMF: " \
            "expected 0 or 1, got $status"
        ;;
esac

run python3 "$qemu_dir/run-qemu.py" --serial "$serial" \
    --disk "$disk_one" --ovmf-code "$ovmf_code" \
    --expect test --dry-run
assert_status 2 "$status" "run-qemu.py requires both OVMF files"

run python3 "$qemu_dir/run-qemu.py" --serial "$serial" \
    --disk "$disk_one" --ovmf-code "$ovmf_code" \
    --ovmf-vars "$ovmf_vars" --timeout 1
assert_status 2 "$status" "run-qemu.py requires an expectation"

run python3 "$qemu_dir/run-qemu.py" --serial "$serial" \
    --disk "$disk_one" --ovmf-code "$ovmf_code" \
    --ovmf-vars "$ovmf_vars" --expect test --timeout nan
assert_status 2 "$status" "run-qemu.py rejects a non-finite timeout"

# Shared helpers: log format, polling, accelerator, and OVMF overrides.
# shellcheck source=/dev/null
. "$lib_dir/log.sh"
log_init probe
assert_eq "probe: info message" "$(log_info info message)" "log_info format"
log_init
assert_eq "keel: default" "$(log_info default)" "default log prefix"
run sh -c '. "$1"; log_init probe; log_die boom' sh "$lib_dir/log.sh"
assert_status 1 "$status" "log_die status"
assert_eq "probe: boom" "$(cat "$test_tmp/err")" "log_die message"

# shellcheck source=/dev/null
. "$lib_dir/wait.sh"
run wait_for 0 true
assert_status 0 "$status" "wait_for immediate success"
run wait_for 0 false
assert_status 124 "$status" "wait_for zero timeout"
run wait_for nope true
assert_status 2 "$status" "wait_for bad timeout"

# shellcheck source=/dev/null
. "$lib_dir/qemu.sh"
run qemu_accel tcg
assert_status 0 "$status" "qemu_accel tcg"
assert_eq "tcg" "$(cat "$test_tmp/out")" "qemu_accel tcg output"
run qemu_accel bogus
assert_status 2 "$status" "qemu_accel bad mode"
run qemu_accel auto
assert_status 0 "$status" "qemu_accel auto"
case "$(cat "$test_tmp/out")" in
    kvm|tcg) ;;
    *) test_fail "qemu_accel auto returned an unexpected value" ;;
esac

# shellcheck disable=SC2034
KEEL_OVMF_CODE=$ovmf_code
KEEL_OVMF_VARS=$ovmf_vars
run qemu_find_ovmf
assert_status 0 "$status" "qemu_find_ovmf explicit"
assert_eq "$ovmf_code" "$QEMU_OVMF_CODE" "qemu_find_ovmf code"
assert_eq "$ovmf_vars" "$QEMU_OVMF_VARS" "qemu_find_ovmf vars"
# shellcheck disable=SC2034
KEEL_OVMF_VARS=
run qemu_find_ovmf
assert_status 2 "$status" "qemu_find_ovmf rejects half an override"
unset KEEL_OVMF_CODE KEEL_OVMF_VARS

test_finish test-qemu-tools
