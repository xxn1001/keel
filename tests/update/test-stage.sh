#!/bin/sh
# Stage checks for keel-update. No root, no block devices, no QEMU.
set -eu

test_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$test_dir/../initrd/lib.sh"

: "${KEEL_UPDATE_BIN:?KEEL_UPDATE_BIN is required}"

test_tmp="${TMPDIR:-/tmp}/keel-test-update.$$"
system_dir="$test_tmp/system"
esp="$test_tmp/esp"
payload="$test_tmp/payload"
out_file="$test_tmp/stdout"
err_file="$test_tmp/stderr"
test_status=0
test_out=
test_err=

trap 'rm -rf "$test_tmp"' EXIT HUP INT TERM
mkdir -p "$test_tmp" "$system_dir" "$esp"

fake_bin="$test_tmp/bin"
mkdir -p "$fake_bin"
cat > "$fake_bin/bootctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$BOOTCTL_LOG"
exit "${BOOTCTL_EXIT:-0}"
EOF
chmod +x "$fake_bin/bootctl"
PATH="$fake_bin:$PATH"
export PATH

efivars="$test_tmp/efivars"
mkdir -p "$efivars"
efivars_real=$(realpath "$efivars")
printf '36 25 0:32 / %s rw - efivarfs efivarfs rw\n' "$efivars_real" \
    > "$test_tmp/mountinfo"
KEEL_EFIVARS="$efivars"
KEEL_MOUNTINFO="$test_tmp/mountinfo"
BOOTCTL_LOG="$test_tmp/bootctl.log"
export KEEL_EFIVARS KEEL_MOUNTINFO BOOTCTL_LOG

make_payload() {
    _dir=$1
    mkdir -p "$_dir"
    awk 'BEGIN { for (i = 0; i < 4096; i++) printf "A" }' \
        > "$_dir/rootfs.erofs"
    printf '\342\341\365\340' | \
        dd of="$_dir/rootfs.erofs" bs=1 seek=1024 conv=notrunc 2>/dev/null
    printf 'MZkeel-a-test\n' > "$_dir/keel-a.efi"
    printf 'MZkeel-b-test\n' > "$_dir/keel-b.efi"
    {
        for _name in rootfs.erofs keel-a.efi keel-b.efi; do
            printf '%064d  %s  %s\n' 0 "$(stat -c %s "$_dir/$_name")" \
                "$_name"
        done
    } > "$_dir/manifest.txt"
}

reset_system() {
    rm -rf "$system_dir" "$esp"
    mkdir -p "$system_dir" "$esp"
    truncate -s 64M "$system_dir/root_a"
    truncate -s 64M "$system_dir/root_b"
}

run_stage() {
    : > "$BOOTCTL_LOG"
    test_status=0
    if "$KEEL_UPDATE_BIN" "$@" >"$out_file" 2>"$err_file"; then
        test_status=0
    else
        test_status=$?
    fi
    test_out=$(cat "$out_file")
    test_err=$(cat "$err_file")
}

assert_same() {
    if ! cmp -s "$1" "$2"; then
        test_fail "$3: $1 differs from $2"
    fi
}

assert_prefix() {
    if ! cmp -s -n "$3" "$1" "$2"; then
        test_fail "$4: first $3 bytes of $2 do not match $1"
    fi
}

snapshot() {
    sha256sum "$system_dir/root_a" "$system_dir/root_b" \
        > "$test_tmp/snapshot" 2>/dev/null || true
    if [ -d "$esp" ]; then
        find "$esp" -type f -exec sha256sum {} + 2>/dev/null \
            >> "$test_tmp/snapshot" || true
    fi
}

assert_snapshot() {
    sha256sum "$system_dir/root_a" "$system_dir/root_b" \
        > "$test_tmp/snapshot2" 2>/dev/null || true
    if [ -d "$esp" ]; then
        find "$esp" -type f -exec sha256sum {} + 2>/dev/null \
            >> "$test_tmp/snapshot2" || true
    fi
    if ! cmp -s "$test_tmp/snapshot" "$test_tmp/snapshot2"; then
        test_fail "$1: target/ESP changed on a rejection path"
    fi
}

make_payload "$payload"
rootfs_size=$(stat -c %s "$payload/rootfs.erofs")
uki_size=$(stat -c %s "$payload/keel-b.efi")
export KEEL_SYSTEM_DIR="$system_dir"

# 1. Success: root prefix, exact UKI, and root before UKI.
reset_system
active_hash=$(sha256sum "$system_dir/root_a" | cut -d' ' -f1)
run_stage stage --payload "$payload" --active a --esp "$esp"
assert_status 0 "$test_status" "success status"
assert_prefix "$payload/rootfs.erofs" "$system_dir/root_b" "$rootfs_size" \
    "success root prefix"
assert_same "$payload/keel-b.efi" "$esp/EFI/Linux/keel-b+10.efi" \
    "success UKI"
assert_contains "$(cat "$BOOTCTL_LOG")" \
    "--esp-path=$esp set-oneshot keel-b+10.efi" "success bootctl"
assert_eq "$active_hash" "$(sha256sum "$system_dir/root_a" | cut -d' ' -f1)" \
    "success: active root_a unchanged"
root_mtime=$(stat -c %y "$system_dir/root_b")
uki_mtime=$(stat -c %y "$esp/EFI/Linux/keel-b+10.efi")
# sort -C accepts equal timestamps; the write order is still root then UKI.
if ! printf '%s\n%s\n' "$root_mtime" "$uki_mtime" | sort -C; then
    test_fail "success: root mtime does not sort before UKI mtime"
fi
root_line=$(printf '%s\n' "$test_out" | \
    grep -n " -> $system_dir/root_b " | head -1 | cut -d: -f1)
uki_line=$(printf '%s\n' "$test_out" | \
    grep -n " -> $esp/EFI/Linux/keel-b+10.efi " | head -1 | cut -d: -f1)
if [ -z "$root_line" ] || [ -z "$uki_line" ] || \
    [ "$root_line" -ge "$uki_line" ]; then
    test_fail "success: root write log does not precede UKI write log"
fi

# 1b. Active b writes A and keel-a, leaving B untouched.
reset_system
root_b_hash=$(sha256sum "$system_dir/root_b" | cut -d' ' -f1)
run_stage stage --payload "$payload" --active b --esp "$esp"
assert_status 0 "$test_status" "active b status"
assert_prefix "$payload/rootfs.erofs" "$system_dir/root_a" "$rootfs_size" \
    "active b root prefix"
assert_same "$payload/keel-a.efi" "$esp/EFI/Linux/keel-a+10.efi" \
    "active b UKI"
assert_contains "$(cat "$BOOTCTL_LOG")" \
    "--esp-path=$esp set-oneshot keel-a+10.efi" "active b bootctl"
assert_eq "$root_b_hash" "$(sha256sum "$system_dir/root_b" | cut -d' ' -f1)" \
    "active b: root_b unchanged"

# 2. Dry-run: plan printed, no writes, no directory creation.
reset_system
before_hash=$(sha256sum "$system_dir/root_b" | cut -d' ' -f1)
run_stage stage --payload "$payload" --active a --esp "$esp" --dry-run
assert_status 0 "$test_status" "dry-run status"
assert_contains "$test_out" "plan: active=a target=b" "dry-run active plan"
assert_contains "$test_out" \
    "plan: root=$system_dir/root_b bytes=$rootfs_size" "dry-run root plan"
assert_contains "$test_out" \
    "plan: uki=$esp/EFI/Linux/keel-b+10.efi bytes=$uki_size" \
    "dry-run UKI plan"
assert_eq "$before_hash" "$(sha256sum "$system_dir/root_b" | cut -d' ' -f1)" \
    "dry-run: root_b unchanged"
assert_not_exists "$esp/EFI" "dry-run: ESP directory created"
assert_not_exists "$esp/EFI/Linux/keel-b+10.efi.tmp" "dry-run: temp file"

# 3. Payload larger than the target LV.
big_payload="$test_tmp/payload-big"
make_payload "$big_payload"
truncate -s $((64 * 1024 * 1024 + 1)) "$big_payload/rootfs.erofs"
reset_system
snapshot
before_hash=$(sha256sum "$system_dir/root_b" | cut -d' ' -f1)
run_stage stage --payload "$big_payload" --active a --esp "$esp"
assert_status 2 "$test_status" "oversized rootfs status"
assert_contains "$test_err" \
    "rootfs.erofs does not fit in $system_dir/root_b" \
    "oversized rootfs message"
assert_eq "$before_hash" "$(sha256sum "$system_dir/root_b" | cut -d' ' -f1)" \
    "oversized rootfs: target unchanged"
assert_snapshot "oversized rootfs"

# 4. Missing target UKI in the payload.
missing_payload="$test_tmp/payload-missing"
make_payload "$missing_payload"
rm -f "$missing_payload/keel-b.efi"
snapshot
run_stage stage --payload "$missing_payload" --active a --esp "$esp"
assert_status 2 "$test_status" "missing payload file status"
assert_contains "$test_err" \
    "payload is missing keel-b.efi: $missing_payload" \
    "missing payload file message"
assert_snapshot "missing payload file"

# 5. Bad erofs magic and bad PE magic.
bad_erofs="$test_tmp/payload-bad-erofs"
make_payload "$bad_erofs"
printf 'XXXX' | dd of="$bad_erofs/rootfs.erofs" bs=1 seek=1024 \
    conv=notrunc 2>/dev/null
snapshot
run_stage stage --payload "$bad_erofs" --active a --esp "$esp"
assert_status 2 "$test_status" "bad erofs magic status"
assert_contains "$test_err" "not a usable image: $bad_erofs/rootfs.erofs" \
    "bad erofs magic message"
assert_snapshot "bad erofs magic"

bad_pe="$test_tmp/payload-bad-pe"
make_payload "$bad_pe"
printf 'no' > "$bad_pe/keel-a.efi"
snapshot
run_stage stage --payload "$bad_pe" --active a --esp "$esp"
assert_status 2 "$test_status" "bad PE magic status"
assert_contains "$test_err" "not a usable image: $bad_pe/keel-a.efi" \
    "bad PE magic message"
assert_snapshot "bad PE magic"

# 6. Invalid active slot.
reset_system
snapshot
run_stage stage --payload "$payload" --active z --esp "$esp"
assert_status 2 "$test_status" "invalid active status"
assert_contains "$test_err" "invalid --active: z" "invalid active message"
assert_snapshot "invalid active"

# 7. Missing target LV.
system_missing="$test_tmp/system-missing"
mkdir -p "$system_missing"
truncate -s 64M "$system_missing/root_a"
KEEL_SYSTEM_DIR="$system_missing"
export KEEL_SYSTEM_DIR
run_stage stage --payload "$payload" --active a --esp "$esp"
assert_status 3 "$test_status" "missing target LV status"
assert_contains "$test_err" \
    "target LV is missing: $system_missing/root_b" \
    "missing target LV message"
KEEL_SYSTEM_DIR="$system_dir"
export KEEL_SYSTEM_DIR

# 7b. Target aliases the active slot.
reset_system
rm -f "$system_dir/root_b"
ln -s root_a "$system_dir/root_b"
active_hash=$(sha256sum "$system_dir/root_a" | cut -d' ' -f1)
snapshot
run_stage stage --payload "$payload" --active a --esp "$esp"
assert_status 3 "$test_status" "aliased target status"
assert_contains "$test_err" "aliases the active slot" \
    "aliased target message"
assert_eq "$active_hash" "$(sha256sum "$system_dir/root_a" | cut -d' ' -f1)" \
    "aliased target: active root unchanged"
assert_snapshot "aliased target"

# 7c. Exact fit succeeds; one byte short is rejected.
reset_system
truncate -s "$rootfs_size" "$system_dir/root_b"
run_stage stage --payload "$payload" --active a --esp "$esp"
assert_status 0 "$test_status" "exact-fit status"
assert_prefix "$payload/rootfs.erofs" "$system_dir/root_b" "$rootfs_size" \
    "exact-fit root prefix"
reset_system
truncate -s $((rootfs_size - 1)) "$system_dir/root_b"
snapshot
run_stage stage --payload "$payload" --active a --esp "$esp"
assert_status 2 "$test_status" "one-byte-short status"
assert_contains "$test_err" "does not fit" "one-byte-short message"
assert_snapshot "one-byte-short"

# 8. Mounted target LV via a fake mountinfo.
reset_system
real_target=$(realpath "$system_dir/root_b")
printf '36 25 0:32 / %s rw - ext4 /dev/loop0 rw\n' "$real_target" \
    > "$test_tmp/mountinfo-target"
KEEL_MOUNTINFO="$test_tmp/mountinfo-target"
export KEEL_MOUNTINFO
snapshot
run_stage stage --payload "$payload" --active a --esp "$esp"
assert_status 3 "$test_status" "mounted target status"
assert_contains "$test_err" "target LV is mounted: $system_dir/root_b" \
    "mounted target message"
assert_snapshot "mounted target"
# Restore the efivarfs fixture so later switching cases see it mounted.
KEEL_MOUNTINFO="$test_tmp/mountinfo"
export KEEL_MOUNTINFO

# 9. Missing ESP directory.
reset_system
esp_missing="$test_tmp/esp-missing"
rm -rf "$esp_missing"
snapshot
run_stage stage --payload "$payload" --active a --esp "$esp_missing"
assert_status 3 "$test_status" "missing ESP status"
assert_contains "$test_err" "ESP directory is missing: $esp_missing" \
    "missing ESP message"
assert_snapshot "missing ESP"

# 10. Invalid timeouts.
reset_system
for bad_timeout in 0 abc 86401; do
    snapshot
    run_stage stage --payload "$payload" --active a --esp "$esp" \
        --timeout "$bad_timeout"
    assert_status 2 "$test_status" "invalid timeout $bad_timeout status"
    assert_contains "$test_err" "timeout" \
        "invalid timeout $bad_timeout message"
    assert_snapshot "invalid timeout $bad_timeout"
done

# 11. UKI rename failure after a successful root write.
reset_system
mkdir -p "$esp/EFI/Linux/keel-b+10.efi"
run_stage stage --payload "$payload" --active a --esp "$esp"
assert_status 1 "$test_status" "UKI rename failure status"
assert_prefix "$payload/rootfs.erofs" "$system_dir/root_b" "$rootfs_size" \
    "UKI rename failure root write"
assert_not_exists "$esp/EFI/Linux/keel-b+10.efi.tmp" \
    "UKI rename failure temp file"
if [ ! -d "$esp/EFI/Linux/keel-b+10.efi" ]; then
    test_fail "UKI rename failure: old target directory removed"
fi

# 12. --active omitted: read slot=a from <state-dir>/boot-ok.
reset_system
state="$test_tmp/state"
mkdir -p "$state"
printf '2026-12-07T00:00:00Z slot=a boot_id=test\n' > "$state/boot-ok"
run_stage stage --payload "$payload" --state-dir "$state" --esp "$esp"
assert_status 0 "$test_status" "boot-ok slot=a status"
assert_prefix "$payload/rootfs.erofs" "$system_dir/root_b" "$rootfs_size" \
    "boot-ok slot=a root prefix"
assert_same "$payload/keel-b.efi" "$esp/EFI/Linux/keel-b+10.efi" \
    "boot-ok slot=a UKI"
assert_contains "$(cat "$BOOTCTL_LOG")" \
    "--esp-path=$esp set-oneshot keel-b+10.efi" "boot-ok slot=a bootctl"
assert_contains "$test_out" "stage: complete target=b" \
    "boot-ok slot=a completion"

# 13. boot-ok missing: exit 2, no writes, no bootctl.
reset_system
rm -rf "$state"
mkdir -p "$state"
snapshot
run_stage stage --payload "$payload" --state-dir "$state" --esp "$esp"
assert_status 2 "$test_status" "missing boot-ok status"
assert_contains "$test_err" "--active" "missing boot-ok --active hint"
assert_contains "$test_err" "boot-ok" "missing boot-ok path"
assert_snapshot "missing boot-ok"
assert_empty "$(cat "$BOOTCTL_LOG")" "missing boot-ok bootctl log"

# 14. boot-ok malformed: slot=x or no slot token.
for bad_boot_ok in 'slot=x' 'boot_id=test' 'slot=a slot=b'; do
    reset_system
    mkdir -p "$state"
    printf '2026-12-07T00:00:00Z %s\n' "$bad_boot_ok" > "$state/boot-ok"
    snapshot
    run_stage stage --payload "$payload" --state-dir "$state" --esp "$esp"
    assert_status 2 "$test_status" "malformed boot-ok ($bad_boot_ok) status"
    assert_contains "$test_err" "--active" \
        "malformed boot-ok ($bad_boot_ok) --active hint"
    assert_contains "$test_err" "boot-ok" \
        "malformed boot-ok ($bad_boot_ok) path"
    assert_snapshot "malformed boot-ok ($bad_boot_ok)"
    assert_empty "$(cat "$BOOTCTL_LOG")" \
        "malformed boot-ok ($bad_boot_ok) bootctl log"
done

# 15. Dry-run with --active omitted prints the planned set-oneshot.
reset_system
mkdir -p "$state"
printf '2026-12-07T00:00:00Z slot=a boot_id=test\n' > "$state/boot-ok"
before_hash=$(sha256sum "$system_dir/root_b" | cut -d' ' -f1)
run_stage stage --payload "$payload" --state-dir "$state" --esp "$esp" \
    --dry-run
assert_status 0 "$test_status" "boot-ok dry-run status"
assert_contains "$test_out" "plan: active=a target=b" "boot-ok dry-run plan"
assert_contains "$test_out" \
    "plan: bootctl --esp-path=$esp set-oneshot keel-b+10.efi" \
    "boot-ok dry-run bootctl plan"
assert_eq "$before_hash" "$(sha256sum "$system_dir/root_b" | cut -d' ' -f1)" \
    "boot-ok dry-run: root_b unchanged"
assert_not_exists "$esp/EFI/Linux/keel-b+10.efi" \
    "boot-ok dry-run: ESP UKI created"
assert_empty "$(cat "$BOOTCTL_LOG")" "boot-ok dry-run bootctl log"

# 16. --no-switch never runs bootctl, even when the fake would fail.
reset_system
BOOTCTL_EXIT=99
export BOOTCTL_EXIT
run_stage stage --payload "$payload" --active a --esp "$esp" --no-switch
unset BOOTCTL_EXIT
assert_status 0 "$test_status" "no-switch status"
assert_prefix "$payload/rootfs.erofs" "$system_dir/root_b" "$rootfs_size" \
    "no-switch root prefix"
assert_same "$payload/keel-b.efi" "$esp/EFI/Linux/keel-b+10.efi" \
    "no-switch UKI"
assert_empty "$(cat "$BOOTCTL_LOG")" "no-switch bootctl log"
assert_contains "$test_out" "stage: complete target=b" "no-switch completion"

# 17. efivarfs not mounted: exit 1 after the writes, no bootctl.
reset_system
printf '36 25 0:32 / /run rw - tmpfs tmpfs rw\n' \
    > "$test_tmp/mountinfo-noefi"
KEEL_MOUNTINFO="$test_tmp/mountinfo-noefi"
export KEEL_MOUNTINFO
run_stage stage --payload "$payload" --active a --esp "$esp"
assert_status 1 "$test_status" "missing efivarfs status"
assert_contains "$test_err" "efivarfs" "missing efivarfs message"
assert_prefix "$payload/rootfs.erofs" "$system_dir/root_b" "$rootfs_size" \
    "missing efivarfs root write"
assert_same "$payload/keel-b.efi" "$esp/EFI/Linux/keel-b+10.efi" \
    "missing efivarfs UKI write"
assert_empty "$(cat "$BOOTCTL_LOG")" "missing efivarfs bootctl log"
KEEL_MOUNTINFO="$test_tmp/mountinfo"
export KEEL_MOUNTINFO

# 18. bootctl failure: exit 1, no completion, writes already done.
reset_system
BOOTCTL_EXIT=1
export BOOTCTL_EXIT
run_stage stage --payload "$payload" --active a --esp "$esp"
unset BOOTCTL_EXIT
assert_status 1 "$test_status" "bootctl failure status"
assert_contains "$(cat "$BOOTCTL_LOG")" \
    "--esp-path=$esp set-oneshot keel-b+10.efi" "bootctl failure invoked"
case "$test_out" in
    *"stage: complete"*)
        test_fail "bootctl failure: reported stage complete"
        ;;
esac
assert_prefix "$payload/rootfs.erofs" "$system_dir/root_b" "$rootfs_size" \
    "bootctl failure root write"
assert_same "$payload/keel-b.efi" "$esp/EFI/Linux/keel-b+10.efi" \
    "bootctl failure UKI write"

# 19. Dry-run with --no-switch has no bootctl plan line.
reset_system
run_stage stage --payload "$payload" --active a --esp "$esp" \
    --dry-run --no-switch
assert_status 0 "$test_status" "dry-run no-switch status"
assert_contains "$test_out" "plan: active=a target=b" \
    "dry-run no-switch active plan"
case "$test_out" in
    *"plan: bootctl"*)
        test_fail "dry-run no-switch: printed a bootctl plan"
        ;;
esac

test_finish test-stage
